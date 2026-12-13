# LLM Sandbox — Persistent Docker Development Environment

IMAGE_NAME     ?= llm-sandbox
CONTAINER      ?= llm-sandbox
VOLUME         ?= llm-sandbox-home
HOST_PORT      ?= 8080
HOST_BIND      ?= 127.0.0.1
CONTAINER_PORT := 8080
SHARED_DIR     := $(CURDIR)/sbx-shared
SHELL_USER     := gem
SHELL_HINT     ?= make shell
STREAMLIT_HOST_PORT ?= 8501
DOCKER_BUILD_ARGS ?=
DOCKER_RUN_ARGS ?=
TAILSCALE_HOSTNAME ?= llm-sandbox
TAILSCALE_SCRIPT   := scripts/setup-tailscale.sh
TAILSCALE_HTTPS_SCRIPT := scripts/setup-tailscale-https.sh
TAILSCALE_SOCKET   := /var/run/tailscale/tailscaled.sock
TAILSCALE_UP_TIMEOUT ?= 20s
TAILSCALE_GODEBUG ?=
TAILSCALE_SSH ?= 1
TAILSCALE_HTTPS_PORT ?= 443
TAILSCALE_CERT_EXPORT_DIR ?= $(CURDIR)/tailscale-certs
SSH_KEY_FILE       ?= $(HOME)/.ssh/id_ed25519.pub
ANDROID_TAILSCALE_HOSTNAME ?= $(ANDROID_CONTAINER)
ANDROID_IMAGE_NAME ?= llm-sandbox-android
ANDROID_CONTAINER  ?= llm-sandbox-android
ANDROID_VOLUME     ?= llm-sandbox-android-home
ANDROID_HOST_PORT  ?= 8081
ANDROID_STREAMLIT_HOST_PORT ?= 8502
ANDROID_HOST_CHECK        := scripts/android-host-check.sh
ANDROID_DOCKER_ROSETTA   := scripts/android-docker-rosetta.sh
ANDROID_CREATE_AVD        := scripts/android-create-avd.sh
ANDROID_START_EMULATOR    := scripts/android-start-emulator.sh
ANDROID_STOP_EMULATOR     := scripts/android-stop-emulator.sh
ANDROID_CONNECT_CONTAINER := scripts/android-container-connect.sh
CLIPBOARD_INSTALL_SCRIPT := clipboard-bridge/install.sh
CLIPBOARD_ANDROID_INSTALL_SCRIPT := clipboard-bridge/install-android.sh
TAILSCALE_BROWSER_TUNNEL := scripts/tailscale-browser-tunnel.sh
TAILSCALE_BROWSER_LOCAL_PORT ?= 18080
ANDROID_TAILSCALE_BROWSER_LOCAL_PORT ?= 18081
ANDROID_AVD_NAME          ?= llm_sandbox_pixel_9_pro_api_36_1
ANDROID_DEVICE_ID         ?= pixel_9_pro
ANDROID_SYSTEM_IMAGE      ?= system-images;android-36.1;google_apis_playstore;arm64-v8a
ANDROID_AVD_RAM_SIZE      ?= 6144
ANDROID_AVD_VM_HEAP_SIZE  ?= 768
ANDROID_AVD_DATA_PARTITION_SIZE ?= 16384
ANDROID_EMULATOR_PORT     ?= 5560
ANDROID_EMULATOR_TCP_PORT ?= 5561
ANDROID_EMULATOR_DNS_SERVERS ?= 1.1.1.1,8.8.8.8
ANDROID_HOST_ADB_SERVER_PORT ?= 5037
ANDROID_EMULATOR_WINDOW_MODE ?= headless
ANDROID_EMULATOR_WIPE_DATA ?= 0
GEOLOCATION_SCRIPT          := geolocation/geolocation.py
GEOLOCATION_BROWSER_CONFIG  := geolocation/configure-browser.py
GEOLOCATION_SUPERVISOR_CONF := geolocation/supervisord.conf
GEOLOCATION_PYTHON_CONF     := geolocation/python-server.conf
GEOLOCATION_API_EXTENSION   := geolocation/api-extension
GEOLOCATION_CONTAINER_DIR   := /opt/llm-sandbox
GEOLOCATION_ACCURACY        ?= 20
JOYSTICK_BASE_DIR           ?= $(abspath ../joystick-base)
EMULATOR_WEB_URL            ?= http://localhost:$(HOST_PORT)/emulator/

-include .env
export

.PHONY: up start stop restart destroy clean backup status shell build logs help setup-tailscale setup-tailscale-openssh setup-tailscale-https tailscale-status setup-tailscale-android \
	setup-tailscale-android-openssh setup-tailscale-https-android zstore-status zstore-reconnect \
	clipboard-install clipboard-install-android \
	tailscale-browser tailscale-browser-android \
	android-build android-up android-start android-stop android-restart android-clean android-destroy android-backup \
	android-shell android-status android-logs android-prereqs android-avd-create android-emulator-start android-emulator-wipe-data \
	android-emulator-start-visible android-emulator-stop android-connect android-connect-visible \
	docker-rosetta android-docker-rosetta \
	android-up-visible \
	location-install location location-show location-clear \
	emulator-web-up emulator-web-stop emulator-web-restart emulator-web-status emulator-web-logs emulator-web-verify

help: ## Show available targets
	@grep -h -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-24s\033[0m %s\n", $$1, $$2}'

# -- Build ---------------------------------------------------------------------

docker-rosetta: $(ANDROID_DOCKER_ROSETTA) ## Ensure Docker is ready, enabling Rosetta on Apple Silicon
	@'./$(ANDROID_DOCKER_ROSETTA)'

build: Dockerfile setup-ai-tools.sh | docker-rosetta ## Build the Docker image (starts Docker if needed)
	docker build $(DOCKER_BUILD_ARGS) -t $(IMAGE_NAME) .

# -- Lifecycle -----------------------------------------------------------------

up: build ## Create/start the container and run first-time setup
	@CREATE_CONTAINER=0; \
	if docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		CONTAINER_IMAGE=$$(docker container inspect -f '{{.Image}}' $(CONTAINER)); \
		BUILT_IMAGE=$$(docker image inspect -f '{{.Id}}' $(IMAGE_NAME)); \
		if [ "$$CONTAINER_IMAGE" != "$$BUILT_IMAGE" ]; then \
			echo "Container '$(CONTAINER)' uses an outdated image. Recreating it (home volume preserved)..."; \
			docker stop $(CONTAINER) >/dev/null 2>&1 || true; \
			docker rm $(CONTAINER) >/dev/null; \
			CREATE_CONTAINER=1; \
		fi; \
	else \
		CREATE_CONTAINER=1; \
	fi; \
	if [ "$$CREATE_CONTAINER" -eq 0 ]; then \
		STATE=$$(docker container inspect -f '{{.State.Status}}' $(CONTAINER)); \
		if [ "$$STATE" = "running" ]; then \
			echo "Container '$(CONTAINER)' is already running."; \
		else \
			echo "Container '$(CONTAINER)' is $$STATE. Starting..."; \
			docker start $(CONTAINER); \
		fi; \
	else \
		echo "Creating container '$(CONTAINER)'..."; \
		mkdir -p $(SHARED_DIR); \
		docker volume create $(VOLUME) >/dev/null 2>&1 || true; \
		echo "Attempting to start with /dev/net/tun enabled..."; \
		if docker run -d $(DOCKER_RUN_ARGS) \
			--name $(CONTAINER) \
			--hostname $(CONTAINER) \
			-p $(HOST_BIND):$(HOST_PORT):$(CONTAINER_PORT) \
			-p $(HOST_BIND):$(STREAMLIT_HOST_PORT):8501 \
			--cap-add NET_ADMIN \
			--security-opt seccomp=unconfined \
			--device /dev/net/tun \
			-v $(VOLUME):/home/gem \
			-v $(SHARED_DIR):/home/gem/shared:ro \
			$(IMAGE_NAME); then \
			echo "/dev/net/tun enabled."; \
		else \
			echo "Warning: could not attach /dev/net/tun; falling back to userspace mode."; \
			docker run -d $(DOCKER_RUN_ARGS) \
				--name $(CONTAINER) \
				--hostname $(CONTAINER) \
				-p $(HOST_BIND):$(HOST_PORT):$(CONTAINER_PORT) \
				-p $(HOST_BIND):$(STREAMLIT_HOST_PORT):8501 \
				--cap-add NET_ADMIN \
				--security-opt seccomp=unconfined \
				-v $(VOLUME):/home/gem \
				-v $(SHARED_DIR):/home/gem/shared:ro \
				$(IMAGE_NAME); \
		fi; \
		echo "Waiting for container to initialize..."; \
		sleep 5; \
	fi
	@echo "Checking AI tools setup..."
	@docker cp setup-ai-tools.sh $(CONTAINER):/opt/setup-ai-tools.sh
	@docker exec -u root $(CONTAINER) chmod +x /opt/setup-ai-tools.sh
	@docker exec $(CONTAINER) /opt/setup-ai-tools.sh
	@$(MAKE) --no-print-directory location-install
	@echo ""
	@echo "Dashboard: http://localhost:$(HOST_PORT)"
	@echo "Shell:     $(SHELL_HINT)"

start: up ## Alias for 'up'

stop: ## Stop the container (data preserved)
	@if docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		docker stop $(CONTAINER); \
		echo "Container '$(CONTAINER)' stopped."; \
	else \
		echo "Container '$(CONTAINER)' does not exist."; \
	fi

restart: ## Gracefully stop/start the container, then set up Tailscale and clipboard bridge (data preserved)
	@$(MAKE) --no-print-directory stop
	@$(MAKE) --no-print-directory start
	@$(MAKE) --no-print-directory setup-tailscale
	@$(MAKE) --no-print-directory clipboard-install

clean: ## Stop and remove the container (volume preserved)
	@echo "This will stop and remove container '$(CONTAINER)'."
	@echo "Volume '$(VOLUME)' and files in /home/$(SHELL_USER) will be preserved."
	@printf "Proceed with clean? [y/N] "; \
	read -r ANSWER; \
	case "$$ANSWER" in y|Y|yes|YES) ;; *) echo "Canceled."; exit 1;; esac
	@$(MAKE) --no-print-directory stop
	@if docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		docker rm $(CONTAINER); \
		echo "Container '$(CONTAINER)' removed. Volume '$(VOLUME)' preserved."; \
	else \
		echo "Container '$(CONTAINER)' does not exist."; \
	fi

destroy: ## Remove container AND volume (full reset)
	@echo "This will stop and remove container '$(CONTAINER)' and delete volume '$(VOLUME)'."
	@echo "All files stored under /home/$(SHELL_USER) in the sandbox will be permanently deleted."
	@printf "Proceed with destroy (full reset)? [y/N] "; \
	read -r ANSWER; \
	case "$$ANSWER" in y|Y|yes|YES) ;; *) echo "Canceled."; exit 1;; esac
	@$(MAKE) --no-print-directory stop
	@if docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		docker rm $(CONTAINER); \
		echo "Container '$(CONTAINER)' removed."; \
	else \
		echo "Container '$(CONTAINER)' does not exist."; \
	fi
	@if docker volume inspect $(VOLUME) >/dev/null 2>&1; then \
		docker volume rm $(VOLUME); \
		echo "Volume '$(VOLUME)' removed."; \
	else \
		echo "Volume '$(VOLUME)' does not exist."; \
	fi
	@echo "Full reset complete. Next 'make up' will recreate everything."

backup: ## Backup the home volume to a timestamped archive in repo root
	@set -euo pipefail; \
	if ! docker volume inspect $(VOLUME) >/dev/null 2>&1; then \
		echo "Error: Docker volume '$(VOLUME)' does not exist."; \
		exit 1; \
	fi; \
	if ! docker image inspect $(IMAGE_NAME) >/dev/null 2>&1; then \
		echo "Error: Docker image '$(IMAGE_NAME)' is not available. Run 'make build' first."; \
		exit 1; \
	fi; \
	TIMESTAMP=$$(date +%Y-%m-%d-%H%M%S); \
	OUTPUT="$(CURDIR)/$(VOLUME)-$$TIMESTAMP.tgz"; \
	echo "Creating backup: $$OUTPUT"; \
	docker run --rm \
		--entrypoint bash \
		-u root \
		-e OUTPUT_NAME="$(VOLUME)-$$TIMESTAMP.tgz" \
		-v $(VOLUME):/volume:ro \
		-v $(CURDIR):/backup \
		$(IMAGE_NAME) \
		-lc 'set -euo pipefail; tar -czf "/backup/$$OUTPUT_NAME" -C /volume .'; \
	echo "Backup complete: $$OUTPUT"; \
	ls -lh "$$OUTPUT"

# -- Interaction ---------------------------------------------------------------

setup-tailscale: $(TAILSCALE_SCRIPT) ## Install/configure Tailscale + SSH in container and provision direct HTTPS access
	@set -euo pipefail; \
	if ! docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		echo "Container '$(CONTAINER)' does not exist. Run 'make up' first."; \
		exit 1; \
	fi; \
	if ! docker container inspect -f '{{.State.Running}}' $(CONTAINER) | grep -q true; then \
		echo "Container '$(CONTAINER)' is not running. Starting..."; \
		docker start $(CONTAINER) >/dev/null; \
		sleep 3; \
	fi; \
	SSH_KEY_VALUE=""; \
	TS_AUTH_KEY_VALUE="$(TAILSCALE_AUTH_KEY)"; \
	if [ -z "$$TS_AUTH_KEY_VALUE" ]; then \
		echo "Error: TAILSCALE_AUTH_KEY is not set."; \
		echo "Set it in local .env (this repo) or export it in your shell."; \
		echo "Set it explicitly: TAILSCALE_AUTH_KEY=tskey-... make setup-tailscale"; \
		exit 1; \
	fi; \
	if [ -n "$${SSH_PUBLIC_KEY:-}" ]; then \
		SSH_KEY_VALUE="$$SSH_PUBLIC_KEY"; \
	elif [ -f "$(SSH_KEY_FILE)" ]; then \
		SSH_KEY_VALUE="$$(cat "$(SSH_KEY_FILE)")"; \
	elif [ -f "$$HOME/.ssh/id_rsa.pub" ]; then \
		SSH_KEY_VALUE="$$(cat "$$HOME/.ssh/id_rsa.pub")"; \
	fi; \
	docker cp $(TAILSCALE_SCRIPT) $(CONTAINER):/tmp/setup-tailscale.sh; \
	SETUP_RC=0; \
	docker exec -u root \
		-e SHELL_USER="$(SHELL_USER)" \
		-e TAILSCALE_HOSTNAME="$(TAILSCALE_HOSTNAME)" \
		-e TAILSCALE_AUTH_KEY="$$TS_AUTH_KEY_VALUE" \
		-e TAILSCALE_EXTRA_ARGS="$(TAILSCALE_EXTRA_ARGS)" \
		-e TAILSCALE_SOCKET="$(TAILSCALE_SOCKET)" \
		-e TAILSCALE_UP_TIMEOUT="$(TAILSCALE_UP_TIMEOUT)" \
		-e TAILSCALE_GODEBUG="$(TAILSCALE_GODEBUG)" \
		-e TAILSCALE_SSH="$(TAILSCALE_SSH)" \
		-e SSH_PUBLIC_KEY="$$SSH_KEY_VALUE" \
		$(CONTAINER) bash /tmp/setup-tailscale.sh || SETUP_RC=$$?; \
	docker exec -u root $(CONTAINER) rm -f /tmp/setup-tailscale.sh >/dev/null 2>&1 || true; \
	TS_IP="$$(docker exec $(CONTAINER) sh -lc 'tailscale ip -4 2>/dev/null | head -1' || true)"; \
	HAS_TUN="$$(docker exec $(CONTAINER) sh -lc 'if [ -e /dev/net/tun ]; then echo 1; else echo 0; fi' 2>/dev/null || echo 0)"; \
	echo ""; \
	if [ -n "$$TS_IP" ]; then \
		echo "Tailscale IP: $$TS_IP"; \
		case "$(TAILSCALE_SSH)" in \
			1|true|TRUE|yes|YES|on|ON) echo "Tailscale SSH: tailscale ssh $(SHELL_USER)@$(TAILSCALE_HOSTNAME)";; \
		esac; \
		if [ "$$HAS_TUN" = "1" ]; then \
			echo "OpenSSH:       ssh $(SHELL_USER)@$$TS_IP"; \
		else \
			case "$(TAILSCALE_SSH)" in \
				1|true|TRUE|yes|YES|on|ON) echo "Note: userspace mode active; use tailscale ssh command above.";; \
				*) echo "Note: userspace mode active; direct OpenSSH over Tailscale may not be reachable.";; \
			esac; \
		fi; \
	else \
		echo "Tailscale installed but not connected yet."; \
		echo "If login URL was printed above, complete it then run 'make setup-tailscale' again."; \
	fi; \
	if [ "$$SETUP_RC" -ne 0 ]; then \
		exit "$$SETUP_RC"; \
	fi; \
	$(MAKE) --no-print-directory setup-tailscale-https \
		CONTAINER=$(CONTAINER) \
		TAILSCALE_HOSTNAME=$(TAILSCALE_HOSTNAME)

setup-tailscale-openssh: ## Configure Tailscale with Tailscale SSH off so normal OpenSSH key auth handles port 22
	@$(MAKE) --no-print-directory setup-tailscale TAILSCALE_SSH=0

setup-tailscale-https: $(TAILSCALE_HTTPS_SCRIPT) ## Provision HTTPS on the container's Tailscale interface and export the local CA cert
	@set -euo pipefail; \
	if ! docker container inspect -f '{{.State.Running}}' $(CONTAINER) 2>/dev/null | grep -q true; then \
		echo "Container '$(CONTAINER)' is not running. Run 'make up' first."; \
		exit 1; \
	fi; \
	docker cp $(TAILSCALE_HTTPS_SCRIPT) $(CONTAINER):/tmp/setup-tailscale-https.sh; \
	HTTPS_RC=0; \
	docker exec -u root \
		-e SHELL_USER="$(SHELL_USER)" \
		-e TAILSCALE_SOCKET="$(TAILSCALE_SOCKET)" \
		-e TAILSCALE_HTTPS_PORT="$(TAILSCALE_HTTPS_PORT)" \
		$(CONTAINER) bash /tmp/setup-tailscale-https.sh || HTTPS_RC=$$?; \
	docker exec -u root $(CONTAINER) rm -f /tmp/setup-tailscale-https.sh >/dev/null 2>&1 || true; \
	if [ "$$HTTPS_RC" -ne 0 ]; then \
		exit "$$HTTPS_RC"; \
	fi; \
	mkdir -p "$(TAILSCALE_CERT_EXPORT_DIR)"; \
	docker cp $(CONTAINER):/home/$(SHELL_USER)/.tailscale/https/ca.crt "$(TAILSCALE_CERT_EXPORT_DIR)/$(CONTAINER)-root-ca.crt" >/dev/null; \
	HTTPS_URL="$$(docker exec $(CONTAINER) sh -lc 'cat /home/$(SHELL_USER)/.tailscale/https/url.txt 2>/dev/null || true')"; \
	HTTPS_IP_URL="$$(docker exec $(CONTAINER) sh -lc 'cat /home/$(SHELL_USER)/.tailscale/https/ip-url.txt 2>/dev/null || true')"; \
	echo ""; \
	echo "Browser-safe direct access:"; \
	if [ -n "$$HTTPS_URL" ]; then \
		echo "  $$HTTPS_URL"; \
	fi; \
	if [ -n "$$HTTPS_IP_URL" ]; then \
		echo "  $$HTTPS_IP_URL"; \
	fi; \
	echo "Trust this CA on each client device first:"; \
	echo "  $(TAILSCALE_CERT_EXPORT_DIR)/$(CONTAINER)-root-ca.crt"

tailscale-status: ## Show Tailscale + SSH status inside the container
	@if docker container inspect -f '{{.State.Running}}' $(CONTAINER) 2>/dev/null | grep -q true; then \
		docker exec -u root $(CONTAINER) bash -lc '\
			echo "=== Tailscale ==="; \
			tailscale status 2>/dev/null || echo "tailscale not connected"; \
			echo ""; \
			TS_IP=$$(tailscale ip -4 2>/dev/null | head -1 || true); \
			echo "Tailscale IPv4: $${TS_IP:-unavailable}"; \
			echo ""; \
			echo "=== SSHD ==="; \
			ps -eo pid,comm,args | awk '\''$$2 == "sshd" {print; found=1} END {if (!found) print "sshd not running"}'\'''; \
	else \
		echo "Container '$(CONTAINER)' is not running. Run 'make up' first."; \
		exit 1; \
	fi

tailscale-browser: $(TAILSCALE_BROWSER_TUNNEL) ## Open a browser-safe localhost tunnel to the default sandbox over Tailscale SSH
	@TS_IP="$$(docker exec $(CONTAINER) sh -lc 'tailscale ip -4 2>/dev/null | head -1' || true)"; \
	if [ -z "$$TS_IP" ]; then \
		echo "Could not determine the container's Tailscale IP. Run 'make setup-tailscale' first."; \
		exit 1; \
	fi; \
	echo "Raw http://$$TS_IP:8080 is not a secure browser context."; \
	echo "Forwarding localhost:$(TAILSCALE_BROWSER_LOCAL_PORT) -> $$TS_IP:8080 over SSH."; \
	'./$(TAILSCALE_BROWSER_TUNNEL)' "$$TS_IP" "$(TAILSCALE_BROWSER_LOCAL_PORT)" "$(CONTAINER_PORT)" "$(SHELL_USER)"

tailscale-browser-android: $(TAILSCALE_BROWSER_TUNNEL) ## Open a browser-safe localhost tunnel to the Android sandbox over Tailscale SSH
	@TS_IP="$$(docker exec $(ANDROID_CONTAINER) sh -lc 'tailscale ip -4 2>/dev/null | head -1' || true)"; \
	if [ -z "$$TS_IP" ]; then \
		echo "Could not determine the Android container's Tailscale IP. Run 'make setup-tailscale-android' first."; \
		exit 1; \
	fi; \
	echo "Raw http://$$TS_IP:8080 is not a secure browser context."; \
	echo "Forwarding localhost:$(ANDROID_TAILSCALE_BROWSER_LOCAL_PORT) -> $$TS_IP:8080 over SSH."; \
	'./$(TAILSCALE_BROWSER_TUNNEL)' "$$TS_IP" "$(ANDROID_TAILSCALE_BROWSER_LOCAL_PORT)" "$(CONTAINER_PORT)" "$(SHELL_USER)"

zstore-status: scripts/zstore-connection.sh ## Check Zstore health, server sign-in and private HTTPS
zstore-reconnect: scripts/zstore-connection.sh ## Renew an expired Zstore sign-in and check connectivity
zstore-status zstore-reconnect:
	@docker exec -i -u gem "$(ANDROID_CONTAINER)" bash -s -- $(@:zstore-%=%) < scripts/zstore-connection.sh
	@host=$$(docker exec -u gem "$(ANDROID_CONTAINER)" cat /home/gem/.tailscale/https/dns-name.txt) && \
		curl -fsS --max-time 15 --retry 2 --noproxy '*' \
			--cacert "$(TAILSCALE_CERT_EXPORT_DIR)/$(ANDROID_CONTAINER)-root-ca.crt" \
			"https://$$host/api/v1/diagnostics/client" -o /dev/null || { \
			echo "The host could not reach Zstore. Check host Tailscale, DNS and the exported CA."; exit 1; }; \
		echo "Zstore is reachable from the host over Tailscale."

setup-tailscale-android: ## Install/configure Tailscale + SSH in the Android container and provision direct HTTPS access
	@$(MAKE) --no-print-directory setup-tailscale \
		CONTAINER=$(ANDROID_CONTAINER) \
		TAILSCALE_HOSTNAME=$(ANDROID_TAILSCALE_HOSTNAME) \
		TAILSCALE_GODEBUG=cpu.all=off

setup-tailscale-android-openssh: ## Configure Android sandbox Tailscale with Tailscale SSH off for normal OpenSSH key auth
	@$(MAKE) --no-print-directory setup-tailscale-android TAILSCALE_SSH=0

setup-tailscale-https-android: ## Provision HTTPS on the Android sandbox Tailscale interface and export the local CA cert
	@$(MAKE) --no-print-directory setup-tailscale-https \
		CONTAINER=$(ANDROID_CONTAINER) \
		TAILSCALE_HOSTNAME=$(ANDROID_TAILSCALE_HOSTNAME)

shell: ## Open a shell in the running container
	@if docker container inspect -f '{{.State.Running}}' $(CONTAINER) 2>/dev/null | grep -q true; then \
		docker exec -it -u $(SHELL_USER) -w /home/$(SHELL_USER) $(CONTAINER) bash -l; \
	else \
		echo "Container '$(CONTAINER)' is not running. Run 'make up' first."; \
		exit 1; \
	fi

status: ## Show container and volume status
	@echo "=== Container ==="
	@if docker container inspect $(CONTAINER) >/dev/null 2>&1; then \
		docker container inspect -f \
			'Name:    {{.Name}}\nState:   {{.State.Status}}\nStarted: {{.State.StartedAt}}\nImage:   {{.Config.Image}}' \
			$(CONTAINER); \
		echo "Ports:   $(HOST_BIND):$(HOST_PORT)->$(CONTAINER_PORT), $(HOST_BIND):$(STREAMLIT_HOST_PORT)->8501"; \
	else \
		echo "Container '$(CONTAINER)' does not exist."; \
	fi
	@echo ""
	@echo "=== Volume ==="
	@if docker volume inspect $(VOLUME) >/dev/null 2>&1; then \
		docker volume inspect -f \
			'Name:       {{.Name}}\nDriver:     {{.Driver}}\nMountpoint: {{.Mountpoint}}\nCreated:    {{.CreatedAt}}' \
			$(VOLUME); \
	else \
		echo "Volume '$(VOLUME)' does not exist."; \
	fi

logs: ## Tail container logs
	@docker logs -f $(CONTAINER) 2>/dev/null || echo "Container '$(CONTAINER)' not found."

# -- Browser geolocation -------------------------------------------------------

location-install: $(GEOLOCATION_SCRIPT) $(GEOLOCATION_BROWSER_CONFIG) $(GEOLOCATION_SUPERVISOR_CONF) $(GEOLOCATION_PYTHON_CONF) ## Install/update the live browser location service
	@set -euo pipefail; \
	if ! docker container inspect -f '{{.State.Running}}' $(CONTAINER) 2>/dev/null | grep -q true; then \
		echo "Container '$(CONTAINER)' is not running. Run 'make up' first."; \
		exit 1; \
	fi; \
	docker cp $(GEOLOCATION_SCRIPT) $(CONTAINER):/tmp/geolocation.py.new; \
	docker cp $(GEOLOCATION_BROWSER_CONFIG) $(CONTAINER):/tmp/configure-browser.py.new; \
	docker cp $(GEOLOCATION_SUPERVISOR_CONF) $(CONTAINER):/tmp/geolocation-supervisor.conf.new; \
	docker cp $(GEOLOCATION_PYTHON_CONF) $(CONTAINER):/tmp/geolocation-python-server.conf.new; \
	docker cp $(GEOLOCATION_API_EXTENSION) $(CONTAINER):/tmp/geolocation-api-extension.new; \
	docker exec -u root $(CONTAINER) bash -lc '\
		set -euo pipefail; \
		changed=0; \
		api_changed=0; \
		install -d -m 0755 $(GEOLOCATION_CONTAINER_DIR); \
		if ! cmp -s /tmp/geolocation.py.new $(GEOLOCATION_CONTAINER_DIR)/geolocation.py; then \
			install -m 0755 /tmp/geolocation.py.new $(GEOLOCATION_CONTAINER_DIR)/geolocation.py; changed=1; \
		fi; \
		if ! cmp -s /tmp/configure-browser.py.new $(GEOLOCATION_CONTAINER_DIR)/configure-browser.py; then \
			install -m 0755 /tmp/configure-browser.py.new $(GEOLOCATION_CONTAINER_DIR)/configure-browser.py; \
		fi; \
		if ! cmp -s /tmp/geolocation-supervisor.conf.new /opt/gem/supervisord/geolocation.conf; then \
			install -m 0644 /tmp/geolocation-supervisor.conf.new /opt/gem/supervisord/geolocation.conf; changed=1; \
		fi; \
		if ! cmp -s /tmp/geolocation-python-server.conf.new /opt/gem/supervisord/supervisord.python_srv.conf; then \
			install -m 0644 /tmp/geolocation-python-server.conf.new /opt/gem/supervisord/supervisord.python_srv.conf; api_changed=1; \
		fi; \
		install -d -m 0755 $(GEOLOCATION_CONTAINER_DIR)/api-extension/ui; \
		for file in sitecustomize.py sandbox_geolocation_api.py ui/index.html ui/styles.css ui/app.js; do \
			if ! cmp -s "/tmp/geolocation-api-extension.new/$$file" "$(GEOLOCATION_CONTAINER_DIR)/api-extension/$$file"; then \
				install -m 0644 "/tmp/geolocation-api-extension.new/$$file" "$(GEOLOCATION_CONTAINER_DIR)/api-extension/$$file"; \
				api_changed=1; \
			fi; \
		done; \
		rm -f /tmp/geolocation.py.new /tmp/configure-browser.py.new /tmp/geolocation-supervisor.conf.new /tmp/geolocation-python-server.conf.new; \
		rm -rf /tmp/geolocation-api-extension.new; \
		if ! python3 $(GEOLOCATION_CONTAINER_DIR)/configure-browser.py check; then \
			echo "Applying one-time sandbox Chromium geolocation permission migration..."; \
			supervisorctl stop browser >/dev/null; \
			python3 $(GEOLOCATION_CONTAINER_DIR)/configure-browser.py apply; \
			supervisorctl start browser >/dev/null; \
		fi; \
		supervisorctl reread >/dev/null; \
		supervisorctl update >/dev/null; \
		if [ "$$changed" = 1 ] && supervisorctl status sandbox-geolocation 2>/dev/null | grep -q RUNNING; then \
			supervisorctl restart sandbox-geolocation >/dev/null; \
		fi; \
		if [ "$$api_changed" = 1 ] && supervisorctl status python-server 2>/dev/null | grep -Eq "RUNNING|STARTING"; then \
			supervisorctl restart python-server >/dev/null; \
		fi; \
		supervisorctl status sandbox-geolocation python-server'

location: location-install ## Set browser location: COORDS="LAT,LNG" or LAT=... LNG=...
	@set -euo pipefail; \
	if [ -n "$(strip $(COORDS))" ]; then \
		docker exec -u $(SHELL_USER) $(CONTAINER) python3 $(GEOLOCATION_CONTAINER_DIR)/geolocation.py \
			set "$(COORDS)" "$(GEOLOCATION_ACCURACY)"; \
	elif [ -n "$(strip $(LAT))" ] && [ -n "$(strip $(LNG))" ]; then \
		docker exec -u $(SHELL_USER) $(CONTAINER) python3 $(GEOLOCATION_CONTAINER_DIR)/geolocation.py \
			set "$(LAT)" "$(LNG)" "$(GEOLOCATION_ACCURACY)"; \
	else \
		echo 'Usage: make location COORDS="35.906275, -115.076392"'; \
		echo '   or: make location LAT=35.906275 LNG=-115.076392'; \
		exit 2; \
	fi
	@echo "The sandbox browser will use the new location within about one second."

location-show: location-install ## Show the current browser location override
	@docker exec -u $(SHELL_USER) $(CONTAINER) python3 $(GEOLOCATION_CONTAINER_DIR)/geolocation.py show

location-clear: location-install ## Disable the override and restore native browser location behavior
	@docker exec -u $(SHELL_USER) $(CONTAINER) python3 $(GEOLOCATION_CONTAINER_DIR)/geolocation.py clear
	@echo "The sandbox browser will clear the override within about one second."

# -- Human Android Emulator Web UI --------------------------------------------

emulator-web-up: up ## Start joystick-base and publish its touch-capable UI through this sandbox
	@test -f '$(JOYSTICK_BASE_DIR)/Makefile' || { echo "joystick-base not found at $(JOYSTICK_BASE_DIR)"; exit 1; }
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-start
	@echo "Android emulator: $(EMULATOR_WEB_URL)"

emulator-web-stop: ## Stop the joystick-base web gateway without stopping Android
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-stop

emulator-web-restart: ## Restart the joystick-base web gateway and verify the sandbox route
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-restart
	@curl -fsS --max-time 10 '$(EMULATOR_WEB_URL)healthz'
	@echo

emulator-web-status: ## Show host gateway and sandbox-route health
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-status
	@echo ""
	@echo "=== Sandbox route ==="
	@curl -fsS --max-time 10 '$(EMULATOR_WEB_URL)healthz'
	@echo

emulator-web-logs: ## Show recent joystick-base browser-stream gateway logs
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-logs

emulator-web-verify: ## Verify installed host assets, native gRPC, and the public sandbox route
	@$(MAKE) --no-print-directory -C '$(JOYSTICK_BASE_DIR)' web-verify
	@curl -fsS --max-time 10 '$(EMULATOR_WEB_URL)healthz'
	@echo

clipboard-install: $(CLIPBOARD_INSTALL_SCRIPT) ## Install the clipboard bridge into the default sandbox
	@DEFAULT_CONTAINER='$(CONTAINER)' \
	DASHBOARD_URL='http://localhost:$(HOST_PORT)' \
	'./$(CLIPBOARD_INSTALL_SCRIPT)' '$(CONTAINER)'

clipboard-install-android: $(CLIPBOARD_ANDROID_INSTALL_SCRIPT) ## Install the clipboard bridge into the optional Android sandbox
	@DEFAULT_CONTAINER='$(ANDROID_CONTAINER)' \
	DASHBOARD_URL='http://localhost:$(ANDROID_HOST_PORT)' \
	'./$(CLIPBOARD_ANDROID_INSTALL_SCRIPT)' '$(ANDROID_CONTAINER)'

# -- Optional Android Sandbox --------------------------------------------------

android-build: ## Build the optional Android-enabled sandbox image
	@$(MAKE) --no-print-directory build \
		IMAGE_NAME=$(ANDROID_IMAGE_NAME) \
		DOCKER_BUILD_ARGS='--platform=linux/amd64 --build-arg ENABLE_ANDROID=1'

android-docker-rosetta: docker-rosetta ## Alias for 'docker-rosetta'

android-prereqs: $(ANDROID_HOST_CHECK) ## Check optional host prerequisites for Android support
	@ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' \
	ANDROID_DEVICE_ID='$(ANDROID_DEVICE_ID)' \
	ANDROID_SYSTEM_IMAGE='$(ANDROID_SYSTEM_IMAGE)' \
	ANDROID_AVD_RAM_SIZE='$(ANDROID_AVD_RAM_SIZE)' \
	ANDROID_AVD_VM_HEAP_SIZE='$(ANDROID_AVD_VM_HEAP_SIZE)' \
	ANDROID_AVD_DATA_PARTITION_SIZE='$(ANDROID_AVD_DATA_PARTITION_SIZE)' \
	ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_EMULATOR_DNS_SERVERS='$(ANDROID_EMULATOR_DNS_SERVERS)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	'./$(ANDROID_HOST_CHECK)'

android-avd-create: android-prereqs $(ANDROID_CREATE_AVD) ## Create the deterministic optional host Pixel 9 Pro AVD
	@ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' \
	ANDROID_DEVICE_ID='$(ANDROID_DEVICE_ID)' \
	ANDROID_SYSTEM_IMAGE='$(ANDROID_SYSTEM_IMAGE)' \
	ANDROID_AVD_RAM_SIZE='$(ANDROID_AVD_RAM_SIZE)' \
	ANDROID_AVD_VM_HEAP_SIZE='$(ANDROID_AVD_VM_HEAP_SIZE)' \
	ANDROID_AVD_DATA_PARTITION_SIZE='$(ANDROID_AVD_DATA_PARTITION_SIZE)' \
	ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	'./$(ANDROID_CREATE_AVD)'

android-emulator-start: android-avd-create $(ANDROID_START_EMULATOR) ## Start the optional host Android emulator and expose ADB/TCP
	@ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' \
	ANDROID_DEVICE_ID='$(ANDROID_DEVICE_ID)' \
	ANDROID_SYSTEM_IMAGE='$(ANDROID_SYSTEM_IMAGE)' \
	ANDROID_AVD_RAM_SIZE='$(ANDROID_AVD_RAM_SIZE)' \
	ANDROID_AVD_VM_HEAP_SIZE='$(ANDROID_AVD_VM_HEAP_SIZE)' \
	ANDROID_AVD_DATA_PARTITION_SIZE='$(ANDROID_AVD_DATA_PARTITION_SIZE)' \
	ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_EMULATOR_DNS_SERVERS='$(ANDROID_EMULATOR_DNS_SERVERS)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	ANDROID_EMULATOR_WINDOW_MODE='$(ANDROID_EMULATOR_WINDOW_MODE)' \
	ANDROID_EMULATOR_WIPE_DATA='$(ANDROID_EMULATOR_WIPE_DATA)' \
	'./$(ANDROID_START_EMULATOR)'

android-emulator-start-visible: ## Start the optional host Android emulator with a visible window
	@$(MAKE) --no-print-directory android-emulator-start \
		ANDROID_EMULATOR_WINDOW_MODE=windowed

android-emulator-wipe-data: android-emulator-stop ## Reset the managed emulator /data partition, then start it again
	@$(MAKE) --no-print-directory android-emulator-start \
		ANDROID_EMULATOR_WIPE_DATA=1

android-emulator-stop: $(ANDROID_STOP_EMULATOR) ## Stop the optional host Android emulator managed by this sandbox
	@ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' \
	ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	'./$(ANDROID_STOP_EMULATOR)'

android-connect: android-emulator-start $(ANDROID_CONNECT_CONTAINER) ## Connect the optional Android sandbox container to the host emulator
	@$(MAKE) --no-print-directory up \
		IMAGE_NAME=$(ANDROID_IMAGE_NAME) \
		CONTAINER=$(ANDROID_CONTAINER) \
		VOLUME=$(ANDROID_VOLUME) \
		HOST_PORT=$(ANDROID_HOST_PORT) \
		STREAMLIT_HOST_PORT=$(ANDROID_STREAMLIT_HOST_PORT) \
		SHELL_HINT='make android-shell' \
		DOCKER_BUILD_ARGS='--platform=linux/amd64 --build-arg ENABLE_ANDROID=1' \
		DOCKER_RUN_ARGS='--platform=linux/amd64'
	@ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	'./$(ANDROID_CONNECT_CONTAINER)' '$(ANDROID_CONTAINER)'

android-connect-visible: ## Connect the optional Android sandbox container using a visible host emulator window
	@$(MAKE) --no-print-directory android-connect \
		ANDROID_EMULATOR_WINDOW_MODE=windowed

android-up: android-connect ## Build and start the optional Android-enabled sandbox, host AVD, and ADB bridge

android-up-visible: ## Build and start the optional Android-enabled sandbox with a visible host emulator window
	@$(MAKE) --no-print-directory android-up \
		ANDROID_EMULATOR_WINDOW_MODE=windowed

android-start: android-up ## Alias for 'android-up'

android-stop: ## Stop the optional Android-enabled sandbox container
	@$(MAKE) --no-print-directory stop CONTAINER=$(ANDROID_CONTAINER)

android-restart: ## Gracefully stop/start Android sandbox, then set up Tailscale and clipboard bridge (data preserved)
	@$(MAKE) --no-print-directory android-stop
	@$(MAKE) --no-print-directory android-start
	@$(MAKE) --no-print-directory setup-tailscale-android
	@$(MAKE) --no-print-directory clipboard-install-android

android-clean: ## Stop and remove the optional Android-enabled container (volume preserved)
	@$(MAKE) --no-print-directory clean CONTAINER=$(ANDROID_CONTAINER) VOLUME=$(ANDROID_VOLUME)

android-destroy: ## Remove the optional Android-enabled container and volume (full reset)
	@$(MAKE) --no-print-directory destroy CONTAINER=$(ANDROID_CONTAINER) VOLUME=$(ANDROID_VOLUME)

android-backup: ## Backup the optional Android-enabled home volume to a timestamped archive
	@$(MAKE) --no-print-directory backup IMAGE_NAME=$(ANDROID_IMAGE_NAME) VOLUME=$(ANDROID_VOLUME)

android-shell: ## Open a shell in the optional Android-enabled container
	@$(MAKE) --no-print-directory shell CONTAINER=$(ANDROID_CONTAINER)

android-status: ## Show optional Android sandbox status and current ADB connectivity
	@$(MAKE) --no-print-directory status \
		CONTAINER=$(ANDROID_CONTAINER) \
		VOLUME=$(ANDROID_VOLUME) \
		HOST_PORT=$(ANDROID_HOST_PORT) \
		STREAMLIT_HOST_PORT=$(ANDROID_STREAMLIT_HOST_PORT)
	@echo ""
	@echo "=== Host Android ==="
	@ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' \
	ANDROID_DEVICE_ID='$(ANDROID_DEVICE_ID)' \
	ANDROID_SYSTEM_IMAGE='$(ANDROID_SYSTEM_IMAGE)' \
	ANDROID_AVD_RAM_SIZE='$(ANDROID_AVD_RAM_SIZE)' \
	ANDROID_AVD_VM_HEAP_SIZE='$(ANDROID_AVD_VM_HEAP_SIZE)' \
	ANDROID_AVD_DATA_PARTITION_SIZE='$(ANDROID_AVD_DATA_PARTITION_SIZE)' \
	ANDROID_EMULATOR_PORT='$(ANDROID_EMULATOR_PORT)' \
	ANDROID_EMULATOR_TCP_PORT='$(ANDROID_EMULATOR_TCP_PORT)' \
	ANDROID_HOST_ADB_SERVER_PORT='$(ANDROID_HOST_ADB_SERVER_PORT)' \
	'./$(ANDROID_HOST_CHECK)' --quiet || true
	@ADB_BIN="$$(ANDROID_AVD_NAME='$(ANDROID_AVD_NAME)' ./$(ANDROID_HOST_CHECK) --print-adb 2>/dev/null || true)"; \
	if [ -n "$$ADB_BIN" ]; then \
		"$$ADB_BIN" devices; \
	else \
		echo "Host Android tools not fully available."; \
	fi
	@echo ""
	@echo "=== Container ADB ==="
	@if docker container inspect -f '{{.State.Running}}' $(ANDROID_CONTAINER) 2>/dev/null | grep -q true; then \
		docker exec -u gem $(ANDROID_CONTAINER) bash -lc 'if command -v android-adb >/dev/null 2>&1; then android-adb devices -l; else adb -H host.docker.internal -P $(ANDROID_HOST_ADB_SERVER_PORT) devices -l; fi'; \
	else \
		echo "Container '$(ANDROID_CONTAINER)' is not running. Run 'make android-up' first."; \
	fi

android-logs: ## Tail logs for the optional Android-enabled container
	@$(MAKE) --no-print-directory logs CONTAINER=$(ANDROID_CONTAINER)
