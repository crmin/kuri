# kuri

kuri is a macOS reverse proxy that forwards local HTTP requests to Kubernetes Services. For example, `http://api.default.kuri.localhost/` reaches the `api` Service in the `default` namespace of your current kubeconfig context.

## Quick start

The app runs on macOS Sequoia 15.0 or later on Apple Silicon and Intel Macs.

1. Download `kuri.dmg` from the [latest release](https://github.com/crmin/kuri/releases/latest).
2. Open the DMG, drag kuri to Applications, and eject the disk image.
3. Prepare a kubeconfig with access to your cluster. kuri uses `~/.kube/config` by default.
4. Open `/Applications/kuri.app`. To select a different kubeconfig, use **Settings > General > Kubernetes**. On first launch, kuri saves its settings in `~/.kuri/settings.yaml` and starts the proxy on port 80 by default. macOS may ask for administrator approval to register the listening port.
5. From your terminal, send a request to an HTTP Service with a [default port](#request-hosts) in the current context. Replace `api` and `default` with your Service name and namespace. When the request succeeds, you get the Service's HTTP response.

   ```sh
   curl http://api.default.kuri.localhost/
   ```

Starting with macOS Tahoe (macOS 26), macOS resolves `*.localhost` hostnames to loopback addresses by default. On earlier versions, you may need to map each kuri hostname to `127.0.0.1` in `/etc/hosts` or configure local DNS to resolve those hostnames to loopback.

The DMG is distributed without Developer ID signing or Apple notarization. If Gatekeeper blocks the first launch and you trust the download, follow [Apple's instructions for opening the app](https://support.apple.com/en-us/102445).

## Request hosts

The examples use the default domain `kuri.localhost` and HTTP port 80. Choose which host formats to accept under **Settings > Network > Domain Styles**.

| Host | Target |
| --- | --- |
| `api.default.kuri.localhost` | The default port of `default/api` in your kubeconfig's current context |
| `api.default.dev.kuri.localhost` | The default port of `default/api` in the `dev` context |
| `web.api.default.dev.kuri.localhost` | The TCP port named `web` on `default/api` in the `dev` context |

- The default port is the Service's only port if it uses TCP, or the TCP port named `http` if the Service has multiple ports.
- For a named port, use the name from `spec.ports[].name` as the first label. If you are updating an older URL with a numeric port prefix, replace that prefix with the port name. kuri resolves the selected port's `targetPort` on the Pod. It uses the Service port if `targetPort` is omitted or the Service is headless.
- Use a context alias in the host if you configured one. An alias takes precedence over a context with the same name. Without a custom alias, kuri uses the context name if it is a lowercase DNS label. Otherwise, it uses `ctx-` followed by the first 16 hexadecimal digits of the exact name's SHA-256 hash.
- If you change the listening port, add it after the host and before the path, as in `http://api.default.kuri.localhost:8080/`.

The following command prints the generated label for a context named `dev.cluster`.

```sh
printf 'ctx-%s\n' "$(printf %s 'dev.cluster' | shasum -a 256 | cut -c1-16)"
```

## Menu bar and settings

Click the kuri icon to see the proxy PID, uptime, and active port-forward count. Use the switch to start or stop the proxy. The right-click menu also provides **Start** and **Stop**.

### Copy service URLs

- **Recent Services** shows up to 10 recently accessed services. Hover over the menu item, then click a service to copy its URL.
- **Bookmarked Services** shows the services you saved. Hover over the menu item, search by name, context, namespace, Service, or port name, then click a result to copy its URL. You can copy a bookmarked URL while the proxy is stopped.

To save a service, open **Settings > Bookmark** and click **+**. Enter a name, then choose a context, namespace, Service, and port. Leave **Port Name** blank to use the default port. To copy a URL that opens a specific endpoint, enter a **URI Path** such as `v1/health`.

Double-click a row to edit it, drag it to reorder the list, or select it and click **-** to remove it. You can save a context, namespace, Service, and port combination once.

Each bookmark is tied to the kubeconfig path you used to create it. To copy its URL, select that kubeconfig and enable the bookmark's context and domain style. kuri uses the saved domain, listening port, and context alias. If a setting is pending, apply it before opening the copied URL.

### Configure kuri

Choose **Settings...** or press `Command+,` while the menu is open.

| Tab | What you can change |
| --- | --- |
| **General** | Choose a kubeconfig, enable contexts, and set an alias with the ellipsis button next to a context. Aliases are saved per kubeconfig path. Toggle **Start the reverse proxy when kuri opens** to control automatic startup. Use **Logs** to set the access log directory, maximum size, and maximum retention, or to open the file or its directory. |
| **Bookmark** | Add, edit, reorder, or remove saved Service URLs. |
| **Network** | Set **Service Domain**, **Port**, and **Domain Styles**. Enable **Keep-Alive** and choose its duration and timer start. Enable **Auto Healing** and set the connection check interval. Set the minimum and maximum ports used for forwarding. |
| **About** | View the app version, import or export selected settings as YAML, or reset settings. Context aliases can be included in the export. Import applies them to matching context names in the current kubeconfig. |

To open kuri at login, choose **Open System Settings** next to **Open at Login** in **General**, then add kuri to the macOS **Open at Login** list. With automatic proxy startup enabled, the proxy starts when macOS opens the app. You can also start it explicitly from the menu or CLI.

Changes saved in Settings apply to the running proxy. If a listening port change fails, kuri restores the previous port. Direct edits to `~/.kuri/settings.yaml` take effect the next time the proxy starts.

After replacing the app with a new version, apply any pending port changes. If **General** shows **Update Proxy Registration**, click it to update the app's registration. macOS may ask for administrator approval.

## Commands

Use the CLI bundled with the app to check the proxy status.

```sh
/Applications/kuri.app/Contents/MacOS/kuri status
```

If you [built the CLI from source](#build-from-source), use `./kuri` from the build directory or `kuri` once it is on your `PATH`.

| Command | Description |
| --- | --- |
| `kuri` | Runs the proxy in the foreground and prints logs. Press `Ctrl+C` to stop. |
| `kuri help` | Shows commands and request host formats. |
| `kuri start` | Starts the proxy in the background and prints its PID when ready. |
| `kuri stop` | Stops the background proxy and prints its PID. Returns exit code 1 if no background proxy is running. |
| `kuri status` | Shows the proxy status, PID, start time, and active port forwards. |
| `./kuri install` | Links the built CLI into `/usr/local/bin` and registers the proxy for startup at boot. |
| `kuri uninstall` | Removes the startup registration and the symbolic link, and stops the registered proxy if it is running. |

If the first run needs a launchd registration, macOS asks for administrator approval. kuri reuses an existing registration for your account. launchd reserves the configured port on both IPv4 and IPv6 loopback addresses so the proxy can run as your account. The port stays reserved after you stop the proxy.

### Start at boot

[Build the CLI](#build-from-source) to register the proxy independently of the menu bar app. Run the following command from the directory containing the binary.

```sh
./kuri install
```

The registration can start the proxy at boot or on an incoming HTTP connection when automatic startup is enabled. To update or move an installed CLI, run `./kuri install` from the new binary's directory. The new binary is used the next time the proxy starts.

`kuri stop` or **Quit** pauses automatic startup for the current boot. **Quit** also closes the app and its port forwards. Use **Start** or `kuri start` to resume, or reopen the app with automatic startup enabled. An older registration may ask for administrator approval the first time you resume it.

## Troubleshooting

- If the app fails to open from Finder, check `~/Library/Logs/kuri/startup.log`.
- If another process uses port 80, set a different listening port in **Settings > Network** and include it in your request URL.
- If your kubeconfig uses an exec credential plugin, make sure the account running kuri can authenticate without terminal input. The launchd job's `PATH` includes the standard macOS and Homebrew binary directories.

### Port forwards and access logs

By default, a port forward stays open for 60 minutes after the latest request. You can count from when it opens or disable Keep-Alive to close it when the request finishes. The default local forwarding range is 30000 through 39999. When the range is full, kuri closes the oldest reusable forward to free a port.

Auto Healing is on by default. kuri sends `HEAD /` through open forwards every 10 seconds and tries to restore failed reusable forwards until they expire. You can change the interval or disable automatic checks and recovery in **Settings > Network**.

The access log records request outcomes and proxy start and stop events in JSON Lines format. The defaults are `~/.kuri/access.log`, 100 MiB, and 72 hours. In **Settings > General > Logs**, choose an existing directory and enter a maximum size of 1 to 512 MiB and a maximum retention of 1 to 8760 hours. **Save Log Settings** applies the change to a running proxy. After a directory change, earlier logs stay in the previous directory. kuri checks each entry's format before appending to an existing log in a custom directory. If the directory contains an `access.log` from another program, choose another directory.

kuri checks both limits before each append. When entries expire, kuri removes existing entries due to expire within the next hour or one-sixteenth of the retention period, whichever is shorter. When an append would exceed the size limit, kuri removes the earliest entries to free about 10 percent of that limit.

## Build from source

Build the CLI from the repository root on macOS with Go 1.27.3 and the Xcode Command Line Tools.

```sh
CGO_ENABLED=1 go build -o kuri .
./kuri help
```

### Build the DMG

Packaging requires macOS 14 or later and Python 3.11 or later, in addition to the CLI build tools. Check `python3 --version` and use a newer Python executable for the first command if needed. Run the following commands from the repository root.

```sh
python3 -m venv dist/.venv
. dist/.venv/bin/activate
python -m pip install -r deploy/macos/dmg-requirements.txt
./deploy/macos/build-dmg.sh
python deploy/macos/test_dmg.py dist/kuri.dmg
```

The script creates `dist/kuri.dmg` with a universal app for Apple Silicon and Intel. Pass `--output /path/to/kuri.dmg` to choose a different location. The bundled app and CLI require macOS 15.0 or later.

A build from a clean checkout at a `release/vX.Y.Z` tag uses that version. Development builds use the target version in `deploy/macos/VERSION` and append `-rc{yyyymmddhhmm}` using the build time in UTC. Update the target version in that file when preparing the next release. Write GitHub release titles and notes in English.
