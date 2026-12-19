import json
import os
from datetime import datetime, timezone
from functools import lru_cache

from celery import Celery
from sqlalchemy import update, text

from app import create_app
from app.models import db
from app.models.analysis_task import AnalysisTask
from app.utils.judge import judge_submission


@lru_cache(maxsize=1)
def get_worker_app():
    return create_app()


def save_result(submission_id, result, judge_output):
    """Only the first completed attempt may publish a verdict."""
    app = get_worker_app()
    with app.app_context():
        payload = json.dumps(judge_output)
        try:
            changed = db.session.execute(
                update(AnalysisTask)
                .where(
                    AnalysisTask.submission_id == submission_id,
                    AnalysisTask.result == "pending",
                )
                .values(
                    result=result,
                    testcase_result=payload,
                    stdout=payload,
                    updated_at=datetime.now(timezone.utc),
                )
            )
            if changed.rowcount and db.engine.dialect.name == "postgresql":
                db.session.execute(
                    text("SELECT pg_notify('submission_updates', :payload)"),
                    {"payload": json.dumps({"id": submission_id, "result": result})},
                )
            db.session.commit()
            return bool(changed.rowcount)
        except Exception:
            db.session.rollback()
            raise


celery = Celery("coughoverflow")
celery.conf.broker_url = os.getenv("CELERY_BROKER_URL", "sqs://")
celery.conf.task_default_queue = "celery"
celery.conf.broker_transport_options = {
    "region": os.getenv("AWS_REGION", "ap-southeast-2")
}
celery.conf.task_ignore_result = True
celery.conf.worker_prefetch_multiplier = 1


@celery.task(
    name="process_judge",
    bind=True,
    acks_late=True,
    reject_on_worker_lost=True,
    max_retries=3,
)
def process_judge(self, submission_id: str, problem_id: str, user_code: str):
    """Retry worker failures, while preserving ordinary judge verdicts."""
    try:
        app = get_worker_app()
        with app.app_context():
            task = db.session.get(AnalysisTask, submission_id)
            if task is None or task.result != "pending":
                return

        judge_output = judge_submission(problem_id, submission_id, user_code)
        result = {"ok": "ok", "fail": "fail", "err": "error"}.get(
            judge_output.get("status"), "error"
        )
        save_result(submission_id, result, judge_output)
    except Exception as exc:
        if self.request.retries < self.max_retries:
            raise self.retry(exc=exc, countdown=min(10 * 2 ** self.request.retries, 60))

        # A persistent infrastructure failure should be visible to the user.
        save_result(
            submission_id,
            "error",
            {"status": "err", "message": "Judging failed after retries", "results": []},
        )
        raise
