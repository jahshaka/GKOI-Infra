"""A Secrets Manager stand-in on 127.0.0.1 for real-cli.sh: GetSecretValue and PutSecretValue over the test state.
`fake-endpoint.py <state file> <port file>`. The region is the one the CLI signs its request for."""
import json
import re
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

PATH, PORT = sys.argv[1:3]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        S = json.load(open(PATH))
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        op = self.headers["X-Amz-Target"].split(".")[-1]
        region = re.search(r"Credential=[^/]+/\d+/([^/]+)/secretsmanager", self.headers["Authorization"]).group(1)
        store, sid = S["secrets"][region], body["SecretId"]
        S["calls"].append(f"{region} {op}")
        if op == "PutSecretValue" and sid in store:
            store[sid] = body["SecretString"]
            S["puts"].append(f"{region} {sid}")
        json.dump(S, open(PATH, "w"))  # before the answer: the test reads the file as soon as the task ends
        if sid not in store:
            self.answer(400, {"__type": "ResourceNotFoundException", "Message": "Secrets Manager can't find the specified secret."})
        elif op == "PutSecretValue":
            self.answer(200, {"Name": sid, "VersionId": "v1", "VersionStages": ["AWSCURRENT"]})
        elif store[sid] is None:
            self.answer(400, {"__type": "ResourceNotFoundException", "Message": "Secrets Manager can't find the specified secret value for staging label: AWSCURRENT"})
        else:
            self.answer(200, {"Name": sid, "SecretString": store[sid], "VersionId": "v1", "VersionStages": ["AWSCURRENT"]})

    def answer(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/x-amz-json-1.1")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


server = HTTPServer(("127.0.0.1", 0), Handler)
open(PORT, "w").write(str(server.server_port))
server.serve_forever()
