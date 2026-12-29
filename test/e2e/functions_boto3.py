"""Contract tests for the functions API, with boto3 as the judge.

functions_test.go runs this file against MINILAMBDA_URL. The expected results
come from the AWS documentation:

  https://docs.aws.amazon.com/lambda/latest/api/API_CreateFunction.html
  https://docs.aws.amazon.com/lambda/latest/api/API_GetFunction.html
  https://docs.aws.amazon.com/lambda/latest/api/API_ListFunctions.html
  https://docs.aws.amazon.com/lambda/latest/api/API_DeleteFunction.html
  https://docs.aws.amazon.com/lambda/latest/api/CommonErrors.html
  https://docs.aws.amazon.com/lambda/latest/dg/gettingstarted-limits.html
  https://docs.aws.amazon.com/lambda/latest/dg/functions-states.html

The deployed service can hold functions of its own, so no test expects an empty
list, and every test deletes what it creates.
"""

import base64
import hashlib
import io
import os
import unittest
import urllib.request
import uuid
import zipfile
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

URL = os.environ["MINILAMBDA_URL"]
ROLE = "arn:aws:iam::000000000000:role/e2e"
MB = 1024 * 1024
HANDLER = b"def handler(event, context):\n    return event\n"


def new_client(**config):
    # Dummy credentials and an explicit endpoint: never the real Lambda.
    return boto3.client(
        "lambda",
        endpoint_url=URL,
        region_name="eu-north-1",
        aws_access_key_id="test",
        aws_secret_access_key="test",
        # A retry would hide a failure. Large uploads are slow through the tunnel.
        config=Config(retries={"total_max_attempts": 1}, read_timeout=300, **config),
    )


client = new_client()
# Sends what boto3 would refuse by itself, so that the service has to refuse it.
unchecked = new_client(parameter_validation=False)


def make_zip(content=HANDLER, compression=zipfile.ZIP_DEFLATED):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression) as archive:
        archive.writestr("app.py", content)
    return buffer.getvalue()


def lasting(configuration):
    """The part of a configuration that does not change while it is created."""
    changing = ("ResponseMetadata", "RevisionId", "State", "LastUpdateStatus")
    return {k: v for k, v in configuration.items() if not k.startswith(changing)}


class FunctionsTest(unittest.TestCase):
    maxDiff = None

    def new_name(self):
        name = f"e2e-{uuid.uuid4().hex}"
        self.addCleanup(self.delete_if_exists, name)
        return name

    def delete_if_exists(self, name):
        try:
            client.delete_function(FunctionName=name)
        except client.exceptions.ResourceNotFoundException:
            pass

    def create(self, using=client, **changes):
        """Creates a function. A change to None leaves that setting out."""
        request = {
            "FunctionName": changes.get("FunctionName") or self.new_name(),
            "Runtime": "python3.14",
            "Role": ROLE,
            "Handler": "app.handler",
            "Code": {"ZipFile": make_zip()},
        } | changes
        return using.create_function(**{k: v for k, v in request.items() if v is not None})

    def assert_refused(self, status, code, call, **arguments):
        with self.assertRaises(ClientError) as caught:
            call(**arguments)
        response = caught.exception.response
        got = (response["ResponseMetadata"]["HTTPStatusCode"], response["Error"]["Code"])
        self.assertEqual(got, (status, code))
        self.assertTrue(response["Error"]["Message"], "the error has no message")

    def assert_unknown(self, name):
        self.assert_refused(
            404, "ResourceNotFoundException", client.get_function, FunctionName=name
        )

    def assert_create_refused(self, status, code, **changes):
        name = self.new_name()
        self.assert_refused(
            status, code, self.create, using=unchecked, **({"FunctionName": name} | changes)
        )
        self.assert_unknown(name)

    # Create

    def test_create_returns_the_configuration(self):
        name, code = self.new_name(), make_zip()
        got = self.create(
            FunctionName=name,
            Code={"ZipFile": code},
            Description="a test",
            Timeout=7,
            MemorySize=256,
            Architectures=["arm64"],
        )

        self.assertEqual(got["ResponseMetadata"]["HTTPStatusCode"], 201)
        self.assertRegex(got["FunctionArn"], rf"^arn:aws:lambda:[a-z0-9-]+:\d{{12}}:function:{name}$")
        self.assertIn(got["State"], ("Pending", "Active"))
        want = {
            "FunctionName": name,
            "Runtime": "python3.14",
            "Role": ROLE,
            "Handler": "app.handler",
            "Description": "a test",
            "Timeout": 7,
            "MemorySize": 256,
            "Architectures": ["arm64"],
            "PackageType": "Zip",
            "Version": "$LATEST",
            "CodeSize": len(code),
            "CodeSha256": base64.b64encode(hashlib.sha256(code).digest()).decode(),
        }
        self.assertEqual({k: got.get(k) for k in want}, want)
        modified = datetime.strptime(got["LastModified"], "%Y-%m-%dT%H:%M:%S.%f%z")
        self.assertLess(abs(datetime.now(timezone.utc) - modified), timedelta(minutes=5))

    def test_create_fills_in_the_defaults(self):
        got = self.create()
        want = {
            "Description": "",
            "Timeout": 3,
            "MemorySize": 128,
            "Architectures": ["x86_64"],
            "PackageType": "Zip",
        }
        self.assertEqual({k: got.get(k) for k in want}, want)

    def test_function_becomes_active(self):
        name = self.create()["FunctionName"]
        client.get_waiter("function_active_v2").wait(
            FunctionName=name, WaiterConfig={"Delay": 1, "MaxAttempts": 10}
        )

    def test_limits_themselves_are_allowed(self):
        for changes in (
            {"Timeout": 1, "MemorySize": 128},
            {"Timeout": 1800, "MemorySize": 10240},
            {"FunctionName": f"e2e-{uuid.uuid4().hex}".ljust(64, "x")},
        ):
            with self.subTest(changes):
                got = self.create(**changes)
                self.addCleanup(self.delete_if_exists, got["FunctionName"])
                self.assertEqual({k: got[k] for k in changes}, changes)

    def test_duplicate_create_changes_nothing(self):
        name = self.create()["FunctionName"]
        before = client.get_function(FunctionName=name)["Configuration"]

        self.assert_refused(
            409,
            "ResourceConflictException",
            self.create,
            FunctionName=name,
            Timeout=9,
            Code={"ZipFile": make_zip(b"other = 1\n")},
        )

        after = client.get_function(FunctionName=name)["Configuration"]
        self.assertEqual(lasting(after), lasting(before))

    def test_only_one_simultaneous_create_wins(self):
        name = self.new_name()

        def attempt(number):
            try:
                self.create(FunctionName=name, Timeout=number)
                return number, "created"
            except ClientError as error:
                return number, error.response["Error"]["Code"]

        with ThreadPoolExecutor(10) as pool:
            results = list(pool.map(attempt, range(1, 11)))

        winners = [number for number, result in results if result == "created"]
        losers = [result for _, result in results if result != "created"]
        self.assertEqual(losers, ["ResourceConflictException"] * 9)
        got = client.get_function(FunctionName=name)["Configuration"]
        self.assertEqual([got["Timeout"]], winners)

    def test_invalid_names_are_refused(self):
        for name in ("has space", "has/slash", "../escape", "has.dot", "x" * 65):
            with self.subTest(name):
                self.assert_refused(
                    400,
                    "InvalidParameterValueException",
                    self.create,
                    using=unchecked,
                    FunctionName=name,
                )

    def test_invalid_settings_are_refused(self):
        for changes in (
            {"Handler": None},
            {"Handler": "has space"},
            {"Runtime": None},
            {"Runtime": "nodejs24.x"},
            {"Runtime": "python3.13"},
            {"Role": "not-an-arn"},
            {"Description": "x" * 257},
            {"Architectures": ["mips"]},
            {"Timeout": 0},
            {"Timeout": 1801},
            {"MemorySize": 127},
            {"MemorySize": 10241},
        ):
            with self.subTest(changes):
                self.assert_create_refused(400, "InvalidParameterValueException", **changes)

    # Our own rule: real Lambda supports these. Ignoring them would mislead.
    def test_unsupported_settings_are_refused(self):
        for changes in (
            {"Layers": ["arn:aws:lambda:eu-north-1:000000000000:layer:x:1"]},
            {"VpcConfig": {"SubnetIds": ["subnet-1"], "SecurityGroupIds": ["sg-1"]}},
            {"Environment": {"Variables": {"KEY": "value"}}},
            {"Tags": {"key": "value"}},
            {"Publish": True},
            {"PackageType": "Image", "Code": {"ImageUri": "example"}},
            {"Code": {"S3Bucket": "bucket", "S3Key": "key"}},
        ):
            with self.subTest(changes):
                self.assert_create_refused(400, "InvalidParameterValueException", **changes)

    def test_unusable_code_is_refused(self):
        for problem, code in {
            "not a zip": b"this is not a zip file",
            "empty": b"",
            "cut off": make_zip()[:-10],
            "over 250 MB unzipped": make_zip(bytes(251 * MB)),
        }.items():
            with self.subTest(problem):
                self.assert_create_refused(
                    400, "InvalidParameterValueException", Code={"ZipFile": code}
                )

    # The service has little memory in acc and prod, so these matter most there.
    def test_almost_50_mb_is_accepted(self):
        code = make_zip(os.urandom(49 * MB), zipfile.ZIP_STORED)
        self.assertEqual(self.create(Code={"ZipFile": code})["CodeSize"], len(code))

    def test_over_50_mb_is_refused(self):
        code = make_zip(os.urandom(51 * MB), zipfile.ZIP_STORED)
        self.assert_create_refused(
            413, "RequestEntityTooLargeException", Code={"ZipFile": code}
        )

    # Get

    def test_get_accepts_name_and_arns(self):
        created = self.create()
        arn = created["FunctionArn"]
        partial_arn = ":".join(arn.split(":")[4:])
        for identifier in (created["FunctionName"], partial_arn, arn):
            with self.subTest(identifier):
                got = client.get_function(FunctionName=identifier)
                self.assertEqual(got["ResponseMetadata"]["HTTPStatusCode"], 200)
                self.assertEqual(lasting(got["Configuration"]), lasting(created))

    def test_get_links_to_the_uploaded_code(self):
        code = make_zip()
        name = self.create(Code={"ZipFile": code})["FunctionName"]
        location = client.get_function(FunctionName=name)["Code"]["Location"]
        self.assertTrue(location.startswith(URL + "/"), f"{location} is not on {URL}")
        with urllib.request.urlopen(location, timeout=30) as response:
            self.assertEqual(response.read(), code)

    # List

    def test_list_shows_the_configuration(self):
        created = self.create()
        pages = client.get_paginator("list_functions").paginate()
        listed = [f for page in pages for f in page["Functions"]]
        matches = [f for f in listed if f["FunctionName"] == created["FunctionName"]]
        self.assertEqual([lasting(f) for f in matches], [lasting(created)])

    def test_list_pages_have_no_gaps_or_repeats(self):
        created = {self.create()["FunctionName"] for _ in range(51)}
        # AWS returns at most 50, even when asked for more.
        for asked, limit in ((None, 50), (100, 50), (20, 20)):
            with self.subTest(asked=asked):
                names, request = [], {"MaxItems": asked} if asked else {}
                while True:
                    page = client.list_functions(**request)
                    names += [f["FunctionName"] for f in page["Functions"]]
                    if not page.get("NextMarker"):
                        self.assertLessEqual(len(page["Functions"]), limit)
                        break
                    self.assertEqual(len(page["Functions"]), limit)
                    request["Marker"] = page["NextMarker"]
                self.assertEqual(len(names), len(set(names)), "a function is listed twice")
                self.assertLessEqual(created, set(names), "a function is missing")

    # Delete

    def test_deleted_function_is_gone(self):
        name = self.create()["FunctionName"]
        # The documentation does not say which success status to expect.
        status = client.delete_function(FunctionName=name)["ResponseMetadata"]["HTTPStatusCode"]
        self.assertEqual(status // 100, 2)
        self.assert_unknown(name)

        self.assertEqual(self.create(FunctionName=name, Timeout=9)["Timeout"], 9)

    def test_delete_accepts_an_arn(self):
        created = self.create()
        client.delete_function(FunctionName=created["FunctionArn"])
        self.assert_unknown(created["FunctionName"])

    def test_unknown_function_is_not_found(self):
        name = self.new_name()
        self.assert_unknown(name)
        self.assert_refused(
            404, "ResourceNotFoundException", client.delete_function, FunctionName=name
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
