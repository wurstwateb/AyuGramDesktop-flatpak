import sqlite3
from pathlib import Path

patch = Path('.github/archive.patch').read_text(encoding='utf8')
sql = patch.split('R"SQL(')[1].split(')SQL"')[0]
sql = '\n'.join(line.removeprefix('+') for line in sql.splitlines())

db=sqlite3.connect(':memory:')
for tab in ('DeletedMessage','EditedMessage'):
 db.execute(f'create table {tab}(userId, fakeId, dialogId, messageId, fromId, entityCreateDate, text, mediaPath)')
 db.executemany(f'insert into {tab} values(?,?,?,?,?,?,?,?)',[(1,1,5,1,9876543210,30,'photo_%','/'),(1,2,6,2,1,31,'self','/'),(2,3,5,1,9876543210,32,'private','/')])
def q(*args): return list(db.execute(sql,(1,*args)))
assert len(q(0,0,0,'',0,0))==4
assert len(q(5,1,9876543210,'_%',0,0))==2
assert len(q(0,0,1,'',3,0))==1
assert not q(0,0,0,'private',0,0)
assert not q(5,0,0,'self',0,0)
assert [r[0] for r in q(0,0,0,'',2,0)]==[2,2]
assert not q(0,0,-1,'',0,0)
db.executemany('insert into DeletedMessage values(?,?,?,?,?,?,?,?)',[(1,i,5,i,80,30,'test','/') for i in range(5,210)])
assert [len(q(5,0,80,'',1,n)) for n in (0,100,200)]==[101,101,5]
print('8 archive SQL checks passed')
