#!/usr/bin/env bash
# The plain Lua tests, then the example on a real debug engine with extension-automation-bridge: built for Linux by the
# Defold build server, run under Xvfb, driven over the bridge's HTTP API by test/e2e.js.
#
#   test/e2e.sh
#
# Needs java, node, curl, Xvfb (xvfb-run) and the engine's GL libraries. BOB is bob.jar 1.14.1, WORK the folder for
# temporary files, GL_LIBS an extra LD_LIBRARY_PATH for libGLU/libOpenGL when the system has none.
set -eo pipefail
cd "$(dirname "$0")/.."

WORK=${WORK:-/var/tmp/devtools-test}
BOB=${BOB:-$HOME/.cache/defold-cli/bob/1.14.1/bob.jar}
BUILD_SERVER=${BUILD_SERVER:-https://build.defold.com}
mkdir -p "$WORK/tmp"

test/run.sh

echo "== debug Linux"
rm -rf "$WORK/linux"
if ! java -Djava.io.tmpdir="$WORK/tmp" -jar "$BOB" --platform x86_64-linux --variant debug --archive \
  --build-server "$BUILD_SERVER" --bundle-output "$WORK/linux" resolve build bundle > "$WORK/linux.log" 2>&1; then
  grep -v '^ *[0-9]*% ' "$WORK/linux.log" | tail -30
  exit 1
fi
ENGINE=$(ls "$WORK"/linux/*/*.x86_64)

# An endpoint for the example's requests on a free port
node -e '
const server = require("http").createServer((req, res) => {
  req.resume()
  req.on("end", () => {
    res.writeHead(200, { "Content-Type": "application/json" })
    res.end(JSON.stringify({ ok: true, session_token: "abc" }))
  })
}).listen(0, "127.0.0.1", () => console.log(server.address().port))
' > "$WORK/endpoint.port" &
ENDPOINT=$!
trap 'kill $ENDPOINT 2>/dev/null || true' EXIT
for _ in $(seq 50); do [ -s "$WORK/endpoint.port" ] && break; sleep 0.1; done
URL="http://127.0.0.1:$(cat "$WORK/endpoint.port")/save?token=abc&x=1"

# The engine on a free service port (DM_SERVICE_PORT=dynamic): another engine may hold 8001
(cd "$(dirname "$ENGINE")" && LD_LIBRARY_PATH="${GL_LIBS:+$GL_LIBS:}$LD_LIBRARY_PATH" DM_SERVICE_PORT=dynamic \
  timeout 120 xvfb-run -a -s '-screen 0 1024x768x24' "$ENGINE" --config=example.url="$URL" > "$WORK/engine.log" 2>&1) &
RUN=$!
trap 'kill $ENDPOINT 2>/dev/null || true; pkill -P $RUN 2>/dev/null || true; kill $RUN 2>/dev/null || true' EXIT

PORT=
for _ in $(seq 100); do
  PORT=$(grep -oE 'Engine service started on port [0-9]+' "$WORK/engine.log" 2>/dev/null | grep -oE '[0-9]+$' || true)
  [ -n "$PORT" ] && grep -q 'Automation Bridge endpoint registered' "$WORK/engine.log" && break
  sleep 0.1
done
[ -n "$PORT" ] || { echo "the engine did not start:"; tail -20 "$WORK/engine.log"; exit 1; }

echo "== protocol"
node test/e2e.js "http://127.0.0.1:$PORT/automation-bridge/v2"
