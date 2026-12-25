"""Run from repository root with initdb and pg_ctl from PostgreSQL 17 on PATH."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory(prefix='clinic-pg-') as sandbox:
    env={k:v for k,v in os.environ.items() if not k.startswith('PG')}
    env.update(PGHOST=sandbox, CLINIC_TEST_CLUSTER=sandbox, PGPORT='5468')
    data=str(Path(sandbox)/'data')
    subprocess.run(['initdb','-D',data,'-A','trust','--locale=C.UTF-8'],env=env,check=True)
    ctl=['pg_ctl','-D',data]
    subprocess.run(ctl+['-l',sandbox+'/db.log','-o',f"-p 5468 -k {sandbox} -h ''",'start'],env=env,check=True)
    try:
        subprocess.run([sys.executable,'tests/periods/check.py'],env=env,check=True)
    finally:
        subprocess.run(ctl+['-m','fast','stop'],env=env,check=True)
