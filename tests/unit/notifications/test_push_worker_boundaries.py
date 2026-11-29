"""Expo delivery failures have stable retry and device-disabling semantics."""
from datetime import datetime, timedelta, timezone
from unittest.mock import MagicMock
from uuid import uuid4

import pytest

from app.jobs.push_notifications_worker import process_batch, process_one


@pytest.mark.parametrize('receipts,response,attempts,old,expected',[
 (False,{'failure':'retry'},1,False,'pending'),
 (False,{'failure':'retry'},4,False,'failed'),
 (False,{'failure':'unknown'},1,False,'unknown'),
 (True,{'failure':'retry'},1,False,'ticket'),
 (True,{'failure':'retry'},1,True,'unknown'),
 (False,{'data':None},1,False,'unknown'),
 (True,{'data':{}},1,False,'ticket'),
 (True,{'data':{}},1,True,'unknown'),
 (False,{'data':{'status':'ok'}},1,False,'unknown'),
 (False,{'data':{'status':'ok','id':'ticket'}},1,False,'ticket'),
 (True,{'data':{'ticket':{'status':'ok'}}},1,False,'accepted'),
 (False,{'data':{'status':'error','details':{'error':'DeviceNotRegistered'}}},1,False,'failed'),
 (False,{'data':{'status':'error','details':{'error':'MessageRateExceeded'}}},1,False,'pending'),
 (False,{'data':{'status':'error','details':{'error':'MessageRateExceeded'}}},4,False,'failed'),
 (False,{'data':{'status':'error'}},1,False,'failed'),
])
def test_delivery_outcome(receipts,response,attempts,old,expected):
    now=datetime(2026,8,17,tzinfo=timezone.utc)
    item={'ticket_id':'ticket','attempts':attempts,'attempted_at':now-timedelta(hours=24 if old else 1),'id':uuid4()}
    repo=MagicMock()
    repo.claim.return_value=item
    expo=MagicMock()
    expo.send.return_value=response
    expo.receipt.return_value=response
    assert process_one(repo,expo,now,receipts)==expected
    assert repo.finish.call_args.args[2]==expected
    if response.get('data',{}):
        assert repo.finish.called


def test_batch_stops_on_empty_queue_and_stop_event():
    repository=MagicMock()
    repository.claim.return_value=None
    stop=MagicMock()
    stop.is_set.return_value=False
    assert process_batch(repository,MagicMock(),stop,False)=={'processed_count':0}
    stop.is_set.return_value=True
    repository.claim.reset_mock()
    assert process_batch(repository,MagicMock(),stop,False)=={'processed_count':0}
    repository.claim.assert_not_called()

@pytest.mark.parametrize('environment,due,raises,exit_status',[
    ('production',False,False,0),
    ('development',True,False,0),
    ('production',False,True,1),
])
def test_worker_once_does_not_poll_after_one_cycle(monkeypatch,environment,due,raises,exit_status):
    from app.jobs import push_notifications_worker as worker
    monkeypatch.setenv('EXPO_PROJECT_ID',str(uuid4()))
    monkeypatch.setenv('PUSH_ENVIRONMENT',environment)
    repo=MagicMock()
    repo.has_due_deliveries.return_value=due
    if raises:
        repo.prepare.side_effect=RuntimeError('database unavailable')
    monkeypatch.setattr(worker,'PushRepository',lambda *_:repo)
    monkeypatch.setattr(worker,'ExpoPush',lambda *_:MagicMock())
    monkeypatch.setattr(worker.signal,'signal',lambda *_:None)
    import app.services.notifications.push_tracking as tracking
    batch=MagicMock()
    monkeypatch.setattr(tracking,'tracked_batch',batch)
    assert worker.main(['--once','--apply-db'])==exit_status
    if due:
        assert batch.call_count==2
    else:
        batch.assert_not_called()


def test_worker_rejects_unapproved_writes_and_unknown_environment(monkeypatch):
    from app.jobs import push_notifications_worker as worker
    with pytest.raises(SystemExit):
        worker.main(['--once'])
    monkeypatch.setenv('EXPO_PROJECT_ID',str(uuid4()))
    monkeypatch.setenv('PUSH_ENVIRONMENT','unknown')
    with pytest.raises(ValueError,match='INVALID_PUSH_ENVIRONMENT'):
        worker.main(['--once','--apply-db'])
