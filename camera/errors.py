class ApiError(Exception):
    """An error returned to the client as ``{"error": msg}`` with HTTP status ``code``."""

    def __init__(self, code, msg):
        super().__init__(msg)
        self.code = code
        self.msg = msg
