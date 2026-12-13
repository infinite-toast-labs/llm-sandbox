# llm sandbox

## Start the sandbox

Run `make start` (or `make up`). Before building, it ensures Docker Desktop is
running using its saved settings and waits for the daemon to become ready. On
Apple Silicon it checks the running VM for Rosetta first, avoiding macOS
settings-file permission prompts when Rosetta is already active. If configuration
is needed, it enables Apple Virtualization Framework and Rosetta, restarting
Docker only if those settings need changing. Repeated starts leave an already
configured, running Docker Desktop alone.

Use `make docker-rosetta` to run just this prerequisite; the existing
`make android-docker-rosetta` command remains an alias. On non-macOS hosts,
the prerequisite checks that the Docker daemon is already available.

## Zstore connection

If Zstore reports that it cannot reach the private server, run
`make zstore-status` from the Mac with Tailscale connected. It checks the
backend, the server's Tailscale sign-in, private forwarding, and the app's
diagnostics endpoint from both the sandbox and the Mac.

If the server needs to sign in, run `make zstore-reconnect`. Open the
Tailscale link, confirm the server is `llm-sandbox-android`, and approve it
in your existing tailnet. After the checks pass, tap **Run private connection
test** in Zstore. Both commands use Zstore's dedicated Tailscale daemon and
leave the containers running.

## Android Pixel 9 Pro in the browser

The sibling `joystick-base` Android emulator is available as a direct,
human-facing browser UI at:

```text
http://localhost:8080/emulator/
```

Start the sandbox, Android phone, authenticated emulator gRPC endpoint, and
browser stream gateway together with:

```bash
make emulator-web-up
```

The page reconnects automatically and provides responsive Back, Home, Recents,
Power, and volume controls. Its display accepts keyboard/mouse input and native
browser pointer events, including concurrent contacts on phones and tablets. Use
the sandbox's HTTPS/Tailscale address with `/emulator/` when connecting from a
phone; mobile browsers restrict several fullscreen and media capabilities on
plain HTTP origins other than localhost.

The **More** menu provides remote keyboard/clipboard input and a confirmed
**Reboot Android** action. Reboot is executed against the fixed emulator from
the macOS host, preserves apps and sign-ins, and reconnects the page only after
Android can render a fresh frame.

For a near-native presentation on the target Pixel 9 Pro, open the HTTPS route
in Chrome, expand **More**, choose **Install app**, and launch **Joystick Base**
from the home screen. The installed PWA runs without Chrome's address and tab
bars, while the existing lower Back/Home/Recents controls remain visible. The
emulator uses the same 20:9, 1280 × 2856 display geometry as the physical phone,
eliminating the large aspect-ratio bars caused by the former tablet profile.

Useful lifecycle and diagnostic commands are:

```bash
make emulator-web-status
make emulator-web-verify
make emulator-web-logs
make emulator-web-restart
make emulator-web-stop       # leaves Android running
```

`JOYSTICK_BASE_DIR` defaults to `../joystick-base` and can be overridden for a
different checkout. The browser path is reverse-proxied through the existing
sandbox nginx service, while the host gateway remains bound to macOS loopback.
The emulator's native gRPC endpoint uses its per-process bearer token; that
token never reaches the browser or the nginx container.

Both host emulator launchers pin QEMU DNS to `1.1.1.1,8.8.8.8` so changing the
Mac's Wi-Fi, VPN, or resolver does not strand Android on a stale launch-time DNS
mapping. The optional `make android-up` AVD accepts a different numeric list via
`ANDROID_EMULATOR_DNS_SERVERS`; its launcher automatically performs the required
data-preserving emulator-process relaunch when the active setting differs.

This route has the same network trust boundary as the existing sandbox VNC UI:
anyone who can reach the sandbox ingress can operate the Android phone. New
containers publish the host ports on `127.0.0.1` by default while Tailscale
terminates inside the container; do not override `HOST_BIND` onto an untrusted
network. Prefer Tailscale HTTPS or put an authenticated reverse proxy in front
of the entire sandbox.

## Browser location override

The Chromium instance visible through the sandbox VNC page supports a
hot-reloadable geolocation override. Set either a Google Maps-style coordinate
pair or separate latitude/longitude values:

```bash
make location COORDS="35.906275, -115.076392"
# Equivalent:
make location LAT=35.906275 LNG=-115.076392
```

The default reported accuracy is 20 meters. Override it when needed:

```bash
make location COORDS="35.906275, -115.076392" GEOLOCATION_ACCURACY=5
```

The change reaches existing and newly opened sandbox tabs within about one
second. It uses Chrome DevTools Protocol inside the `llm-sandbox` container;
it does not change the macOS host location and does not require a container
restart.

Inspect or clear the override with:

```bash
make location-show
make location-clear
```

The same controls are part of the sandbox's existing versioned API and appear
automatically in its OpenAPI document:

```text
UI:       http://localhost:8080/v1/geolocation/ui
Swagger:  http://localhost:8080/v1/docs#/geolocation
OpenAPI:  http://localhost:8080/v1/openapi.json
```

The UI accepts a complete Google Maps-style coordinate pair in one paste, such
as `35.906275, -115.076392`, and immediately fills the individual latitude and
longitude controls.

Core API operations:

```bash
curl http://localhost:8080/v1/geolocation

curl -X PUT http://localhost:8080/v1/geolocation \
  -H 'Content-Type: application/json' \
  -d '{"latitude":35.906275,"longitude":-115.076392,"accuracy":10}'

curl -X DELETE http://localhost:8080/v1/geolocation
```

`GET /v1/geolocation/capabilities` advertises the complete surface, including
partial updates, validation without applying, health, named presets, optional
altitude/motion fields, and a matching IANA timezone override.

The saved setting lives in the sandbox home volume, so it remains active after
`make stop` followed by `make up`. The normal lifecycle remains:

```bash
make up
make stop
```
