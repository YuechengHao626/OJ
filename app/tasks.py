import os
import subprocess
import json
from celery import Celery
from app.models import db
from app.models.analysis_task import AnalysisTask
from app import create_app
from datetime import datetime
from functools import lru_cache
from app.utils.judge import judge_submission
from sqlalchemy import text


@lru_cache(maxsize=1)
def get_worker_app():
    return create_app()


def notify_submission(submission_id, result):
    if db.engine.dialect.name == 'postgresql':
        db.session.execute(
            text("SELECT pg_notify('submission_updates', :payload)"),
            {'payload': json.dumps({'id': submission_id, 'result': result})}
        )

# Celery 配置
celery = Celery('coughoverflow')
celery.conf.broker_url = os.getenv("CELERY_BROKER_URL", "sqs://")
celery.conf.task_default_queue = "celery"
celery.conf.broker_transport_options = {
    "region": os.getenv("AWS_REGION", "ap-southeast-2")
}
celery.conf.task_ignore_result = True

@celery.task(name='process_judge', bind=True)
def process_judge(self, submission_id: str, problem_id: str, user_code: str):
    """处理判题任务"""
    try:
        self.update_state(state='STARTED')
        
        # 直接调用本地判题函数，不再使用docker容器
        judge_output = judge_submission(problem_id, submission_id, user_code)
        
        # 确保judge_output有results字段
        if 'results' not in judge_output:
            judge_output['results'] = []
        
        # 映射状态到数据库字段
        status = judge_output.get('status', 'err')
        if status == 'ok':
            final_result = "accepted"
        elif status == 'fail':
            final_result = "wrong_answer"
        else:  # status == 'err'
            final_result = "error"
        
        # 更新数据库
        app = get_worker_app()
        with app.app_context():
            task = db.session.get(AnalysisTask, submission_id)
            if task:
                # 存储结果
                testcase_result = json.dumps(judge_output)  # 保存完整的judge_output
                
                # 映射judge状态到数据库状态
                status_mapping = {
                    'ok': 'ok',  # 直接显示为PASS
                    'fail': 'fail',
                    'err': 'error'
                }
                
                db_status = status_mapping.get(status, 'error')
                
                task.result = db_status
                task.status = 'completed'  # 不再使用中间状态
                task.updated_at = datetime.utcnow()
                task.testcase_result = testcase_result
                task.stdout = json.dumps(judge_output)  # 将judge输出作为stdout
                notify_submission(submission_id, db_status)
            db.session.commit()
        
        return {
            'status': 'SUCCESS',
            'submission_id': submission_id,
            'judge_status': final_result,
            'result': judge_output
        }
    
    except Exception as e:
        print(f"[ERROR] Celery failed to process task {submission_id}: {e}")
        
        final_result = "error"
        judge_output = {
            "status": "err",
            "message": str(e),
            "results": [{
                "input": "",
                "expected_output": "",
                "actual_output": str(e),
                "pass": False
            }]
        }
        
        app = get_worker_app()
        with app.app_context():
            task = db.session.get(AnalysisTask, submission_id)
            if task:
                task.result = final_result
                task.stdout = f"Internal error: {str(e)}"
                task.testcase_result = json.dumps(judge_output)  # 保存完整的judge_output
                notify_submission(submission_id, final_result)
                db.session.commit()
        
        self.update_state(state='FAILURE')
        return {
            'status': 'FAILURE',
            'error': str(e),
            'submission_id': submission_id
        }
