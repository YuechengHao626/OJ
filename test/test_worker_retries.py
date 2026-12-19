"""Local tests for judge retries and duplicate SQS deliveries."""

import os
import tempfile
import unittest
from unittest.mock import patch

from app import create_app
from app.models import db
from app.models.analysis_task import AnalysisTask
from app.models.user import User
from app.tasks import celery, process_judge, save_result


class WorkerRetryTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.NamedTemporaryFile(suffix=".sqlite", delete=False)
        self.database.close()
        self.url = "sqlite:///" + self.database.name
        self.env_patch = patch.dict(os.environ, {"DATABASE_URL": self.url})
        self.env_patch.start()
        self.app = create_app({"SQLALCHEMY_DATABASE_URI": self.url})
        self.app_patch = patch("app.tasks.get_worker_app", return_value=self.app)
        self.app_patch.start()
        celery.conf.task_always_eager = True
        celery.conf.task_eager_propagates = False

        with self.app.app_context():
            user = User("retry-test", "password")
            db.session.add(user)
            db.session.flush()
            db.session.add(
                AnalysisTask(
                    submission_id="00000000-0000-0000-0000-000000000123",
                    user_id=user.id,
                    problem_id="1",
                    code="print(1)",
                    result="pending",
                )
            )
            db.session.commit()

    def tearDown(self):
        self.app_patch.stop()
        self.env_patch.stop()
        os.unlink(self.database.name)

    def result(self):
        with self.app.app_context():
            return db.session.get(
                AnalysisTask, "00000000-0000-0000-0000-000000000123"
            ).result

    def run_task(self):
        return process_judge.apply_async(
            args=("00000000-0000-0000-0000-000000000123", "1", "print(1)")
        ).get(propagate=True)

    def test_transient_error_retries_then_completes(self):
        self.assertTrue(process_judge.acks_late)
        self.assertTrue(process_judge.reject_on_worker_lost)
        with patch("app.tasks.judge_submission", side_effect=[
            RuntimeError("temporary failure"),
            {"status": "ok", "results": []},
        ]) as judge:
            self.run_task()
        self.assertEqual(judge.call_count, 2)
        self.assertEqual(self.result(), "ok")

    def test_judge_error_is_final_and_duplicate_does_not_overwrite(self):
        with patch("app.tasks.judge_submission", return_value={
            "status": "err", "message": "Student code failed", "results": []
        }) as judge:
            self.run_task()
            self.run_task()
        self.assertEqual(judge.call_count, 1)
        self.assertEqual(self.result(), "error")
        self.assertFalse(save_result(
            "00000000-0000-0000-0000-000000000123",
            "ok", {"status": "ok", "results": []}
        ))
        self.assertEqual(self.result(), "error")

    def test_retry_exhaustion_marks_error(self):
        with patch("app.tasks.judge_submission", side_effect=RuntimeError("down")) as judge:
            with self.assertRaises(RuntimeError):
                self.run_task()
        self.assertEqual(judge.call_count, 4)
        self.assertEqual(self.result(), "error")


if __name__ == "__main__":
    unittest.main()
