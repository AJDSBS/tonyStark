#!/bin/sh
# Reads the request on stdin, answers with one JSON object on stdout. Asks the app to show a notice.
request=$(cat)
echo '{"ok":true,"message":"Hello from a plugin","effects":[{"type":"notify","text":"Hello from the example plugin"}]}'
