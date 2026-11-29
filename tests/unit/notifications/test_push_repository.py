"""Private push queue lease transitions with a fake transaction cursor."""
from contextlib import contextmanager
from datetime import datetime, timezone
from unittest.mock import MagicMock
from uuid import uuid4

import pytest

from app.repositories.push_notifications_repository import PushRepository


@pytest.fixture
def repository():
    repo=PushRepository('project','production')
    cur=MagicMock()
    @contextmanager
    def transaction():
        yield cur
    repo.transaction=transaction
    return repo,cur

def test_due_and_empty_preparation(repository):
    repo,cur=repository
    now=datetime(2026,8,17,tzinfo=timezone.utc)
    cur.fetchone.side_effect=[None,{'id':uuid4()}]
    assert not repo.has_due_deliveries(now)
    assert repo.has_due_deliveries(now,receipts=True)
    assert cur.execute.call_args.args[1][0]=='ticket'
    cur.fetchall.return_value=[]
    assert repo.prepare(now)==0

@pytest.mark.parametrize('receipts,kind,attempts',[(False,'daily_portfolio',2),(False,'economic_reminder',2),(True,'daily_portfolio',1)])
def test_claim_leases(repository,receipts,kind,attempts):
    repo,cur=repository
    now=datetime(2026,8,17,tzinfo=timezone.utc)
    cur.fetchone.return_value={'id':uuid4(),'notification_id':uuid4(),'user_id':uuid4(),'kind':kind,'device_version':None,'updated_at':now,'attempts':1}
    row=repo.claim(now,receipts=receipts)
    assert row['attempts']==attempts and row['lease_token']
    assert row['device_version']==(None if receipts else now)
    delayed=any('next_at=greatest' in str(c.args[0]) for c in cur.execute.call_args_list)
    assert delayed is (not receipts and kind!='economic_reminder')

def test_empty_claim(repository):
    repo,cur=repository
    cur.fetchone.return_value=None
    assert repo.claim(datetime(2026,8,17,tzinfo=timezone.utc)) is None

@pytest.mark.parametrize('status,disable,updated',[('ticket',True,True),('failed',True,False),('sent',False,True)])
def test_finish_device_version_guard(repository,status,disable,updated):
    repo,cur=repository
    now=datetime(2026,8,17,tzinfo=timezone.utc)
    cur.fetchone.return_value={'id':uuid4()} if updated else None
    item={'id':uuid4(),'lease_token':uuid4(),'device_id':uuid4(),'device_version':now,'attempts':4}
    repo.finish(item,now,status,disable=disable)
    changes=[c for c in cur.execute.call_args_list if 'notifications.devices' in c.args[0]]
    assert bool(changes) is (updated and disable)
