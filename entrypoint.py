import logging
import sys

from kmip.services.server import server

# The upstream RotatingFileHandler cannot write to a pipe on Python 3.13, so stdout gets its own handler.
stdout_handler = logging.StreamHandler(sys.stdout)
stdout_handler.setFormatter(logging.Formatter("%(asctime)s - %(name)s - %(levelname)s - %(message)s"))
logging.getLogger("kmip.server").addHandler(stdout_handler)

sys.exit(server.main())
