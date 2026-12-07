import json
import os

import boto3
from sqlalchemy.engine import URL


def get_database_url():
    direct_url = os.getenv("DATABASE_URL")
    if direct_url:
        return direct_url

    secret_arn = os.environ["DB_SECRET_ARN"]
    secret = boto3.client("secretsmanager").get_secret_value(SecretId=secret_arn)
    credentials = json.loads(secret["SecretString"])
    return URL.create(
        "postgresql+psycopg2",
        username=credentials["username"],
        password=credentials["password"],
        host=os.environ["DB_HOST"],
        port=int(os.getenv("DB_PORT", "5432")),
        database=os.environ["DB_NAME"],
    )
