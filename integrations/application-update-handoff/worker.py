"""Read verified update rows from Google Sheets and insert Salesforce review records."""
import argparse
from datetime import date
import json
import os
import re
import sys
from urllib.error import HTTPError
from urllib.parse import quote, urlencode, urlsplit
from urllib.request import Request, urlopen

HEADERS = (
    "Review Status", "Employer", "Job Title", "Update Type", "Suggested Stage",
    "Email Date (Toronto)", "Interview (Toronto)", "Suggested Salesforce Note",
    "Source Email", "Source Record Key",
)
FIELDS = {1: ("Employer_Name__c", 255), 2: ("Job_Title__c", 255),
          3: ("Update_Type__c", 80), 6: ("Interview_Timing__c", 100),
          7: ("Suggested_Note__c", 4000)}
STAGES = {"Recruiter Screening", "Interviewing", "Offer", "Rejected"}
MIN_DATE = date(2026, 11, 9)


class ApiError(Exception):
    def __init__(self, status, codes):
        self.status = status
        self.codes = codes
        super().__init__(f"HTTP {status} ({', '.join(codes)})")


def request(url, method="GET", token=None, data=None, headers=None):
    headers = dict(headers or {})
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if isinstance(data, dict):
        headers["Content-Type"] = "application/json"
        data = json.dumps(data).encode()
    try:
        with urlopen(Request(url, data=data, headers=headers, method=method), timeout=30) as response:
            return json.load(response)
    except HTTPError as error:
        try:
            body = json.load(error)
            errors = body if isinstance(body, list) else [body]
            codes = [str(e.get("errorCode") or "request_failed") for e in errors]
        except (ValueError, AttributeError):
            codes = ["request_failed"]
        raise ApiError(error.code, codes) from None


def sheet_values():
    runtime = request("http://metadata.google.internal/computeMetadata/v1/instance/"
                      "service-accounts/default/token", headers={"Metadata-Flavor": "Google"})
    account = quote(os.environ["SHEETS_SERVICE_ACCOUNT"], safe="@.")
    credential = request(
        f"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/{account}:generateAccessToken",
        method="POST", token=runtime["access_token"],
        data={"scope": ["https://www.googleapis.com/auth/spreadsheets.readonly"]},
    )
    endpoint = "https://sheets.googleapis.com/v4/spreadsheets/" + quote(os.environ["SHEET_ID"], safe="")
    token = credential["accessToken"]
    metadata = request(endpoint + "?fields=sheets.properties(sheetId,title)", token=token)
    tabs = [t["properties"] for t in metadata["sheets"] if t["properties"]["sheetId"] == 104211]
    if len(tabs) != 1 or tabs[0]["title"] != "Application Updates":
        raise ValueError("Expected the Application Updates tab with sheet ID 104211.")
    body = request(endpoint + "/values/" + quote("'Application Updates'!A:J", safe="") +
                   "?valueRenderOption=FORMATTED_VALUE", token=token)
    return body.get("values", [])


def candidate(raw):
    row = tuple(str(v or "").strip() for v in raw)
    row += ("",) * (10 - len(row))
    if row[0].lower() != "needs review":
        return None
    payload = {}
    if not re.fullmatch(r"gmail:[0-9a-f]{1,16}", row[9]):
        raise ValueError("invalid Gmail key")
    payload["Source_Record_Key__c"] = row[9]
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", row[5]) or date.fromisoformat(row[5]) < MIN_DATE:
        raise ValueError("invalid or out-of-scope Toronto email date")
    payload["Email_Date__c"] = row[5]
    if row[4]:
        if row[4] not in STAGES:
            raise ValueError("unsupported suggested stage")
        payload["Suggested_Stage__c"] = row[4]
    if not row[3] or not row[7]:
        raise ValueError("missing update type or supporting note")
    for index, (name, limit) in FIELDS.items():
        if len(row[index]) > limit:
            raise ValueError(f"{name} exceeds its field limit")
        if row[index]:
            payload[name] = row[index]
    return payload


def collect(values):
    if not values or tuple(values[0]) != HEADERS:
        raise ValueError("Unexpected Application Updates headers; nothing was staged.")
    by_key, conflicts = {}, set()
    invalid, duplicates = 0, 0
    for number, raw in enumerate(values[1:], start=2):
        try:
            payload = candidate(raw)
        except ValueError as error:
            invalid += 1
            print(f"Skipped sheet row {number}: {error}", file=sys.stderr)
            continue
        if payload is None:
            continue
        key = payload["Source_Record_Key__c"]
        if key in by_key:
            duplicates += 1
            if payload != by_key[key]:
                conflicts.add(key)
        else:
            by_key[key] = payload
    if conflicts:
        print(f"Skipped {len(conflicts)} conflicting duplicate keys.", file=sys.stderr)
    return [v for k, v in by_key.items() if k not in conflicts], invalid + len(conflicts), duplicates


def salesforce_endpoint():
    login = os.environ["SF_LOGIN_URL"].rstrip("/")
    validate_salesforce_url(login)
    credential = request(
        login + "/services/oauth2/token", method="POST",
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        data=urlencode({"grant_type": "client_credentials",
                        "client_id": os.environ["SF_CLIENT_ID"],
                        "client_secret": os.environ["SF_CLIENT_SECRET"]}).encode(),
    )
    instance = credential["instance_url"].rstrip("/")
    validate_salesforce_url(instance)
    return instance + "/services/data/v67.0/sobjects/Application_Update__c/", credential["access_token"]


def validate_salesforce_url(url):
    parsed = urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or
            not parsed.hostname.endswith(".my.salesforce.com") or
            parsed.netloc != parsed.hostname or parsed.path or parsed.query or parsed.fragment):
        raise ValueError("Expected an HTTPS Salesforce My Domain URL.")


def stage(endpoint, token, rows):
    created = existing = 0
    for payload in rows:
        try:
            result = request(endpoint, method="POST", token=token, data=payload)
        except ApiError as error:
            if error.status == 400 and error.codes == ["DUPLICATE_VALUE"]:
                existing += 1
                continue
            raise
        if result.get("success") is not True or not result.get("id"):
            raise ValueError("Salesforce did not confirm the insert.")
        created += 1
    return created, existing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Insert review records; default is read-only.")
    parser.add_argument("--source-key", help="Limit the run to one verified Gmail key.")
    args = parser.parse_args()
    rows, invalid, duplicates = collect(sheet_values())
    if args.source_key:
        rows = [row for row in rows if row["Source_Record_Key__c"] == args.source_key]
    print(f"Eligible: {len(rows)}. Skipped invalid/conflicting: {invalid}. Duplicate sheet rows: {duplicates}.")
    if args.apply and rows:
        endpoint, token = salesforce_endpoint()
        created, existing = stage(endpoint, token, rows)
        print(f"Staged: {created}. Already staged: {existing}.")
    if args.apply:
        if not rows:
            created, existing = 0, 0
        print(json.dumps({"event": "career_hub_staging_summary", "staged": created,
                          "alreadyStaged": existing, "skipped": invalid, "duplicateRows": duplicates}))
    else:
        print("Preview only. Salesforce was not contacted.")
    return int(bool(invalid))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ApiError, ValueError, OSError, KeyError) as error:
        print(f"Handoff stopped: {error if isinstance(error, (ApiError, ValueError, KeyError)) else type(error).__name__}. "
              "Earlier successful inserts are safe to retry by source key.", file=sys.stderr)
        sys.exit(1)
