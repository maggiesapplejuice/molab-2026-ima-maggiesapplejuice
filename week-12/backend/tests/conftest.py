import os
import tempfile

# Must be set before leavenow modules are imported.
_tmp = tempfile.mkdtemp()
os.environ.setdefault("DATABASE_URL", f"sqlite:///{_tmp}/test.db")
os.environ.setdefault("DATA_DIR", _tmp)
os.environ.setdefault("DEV_AUTH", "1")
os.environ.setdefault("DISABLE_WORKER", "1")
