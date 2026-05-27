# Server bootstrap pipeline

What runs on the CycleCloud VM between `terraform apply` returning and
the web UI being usable. This page exists because the bootstrap is the
most non-obvious part of the deployment — most of the work is invisible
unless you're tailing logs on the VM — and several of its stages are
defences against specific failure modes we hit during development.

The bootstrap is two pieces, rendered + assembled by Terraform:

1. [scripts/build/cloud-config.yaml.tftpl](../scripts/build/cloud-config.yaml.tftpl) —
   a cloud-init `#cloud-config` document. Gets gzipped+base64'd and
   passed as the VM's `custom_data`.
2. [scripts/build/cc-bootstrap.sh.tftpl](../scripts/build/cc-bootstrap.sh.tftpl) —
   a bash script. Rendered first, then **inlined** into the cloud-init
   YAML under `write_files:` as `/usr/local/sbin/cc-bootstrap.sh`. The
   two-step rendering keeps Key Vault references out of cloud-init's
   write_files content; the script fetches secrets at first boot via
   the VM's managed identity.

```mermaid
flowchart TD
  A[terraform apply renders<br/>cloud-config.yaml + cc-bootstrap.sh] --> B[VM boots]
  B --> C[cloud-init bootcmd:<br/>stop dnf-makecache.timer]
  C --> D[cloud-init packages:<br/>installs Java 8, python3.11,<br/>jq, unzip, etc.]
  D --> E[cloud-init runcmd:<br/>wait for rpm lock,<br/>import GPG keys,<br/>dnf install cyclecloud8]
  E --> F[runcmd:<br/>install CycleCloud CLI<br/>via python3.11]
  F --> G[runcmd: invoke<br/>/usr/local/sbin/cc-bootstrap.sh]
  G --> H[cc-bootstrap.sh:<br/>fetch KV secrets,<br/>render account_data.json,<br/>cyclecloud initialize +<br/>cyclecloud account create]
  H --> I[touch /var/lib/cc-bootstrap.done]
```

## cloud-init

### `bootcmd`

Runs **before** the `packages:` module on every boot.

- `systemctl disable --now dnf-makecache.timer`
- `systemctl stop dnf-makecache.service`

**Why:** Rocky 8's cloud image enables `dnf-makecache.timer`, which
fires the service a few seconds into boot and holds
`/var/lib/rpm/.rpm.lock`. cloud-init's `packages:` module then races
against it: the first thing dnf needs to do is import the Rocky and
Microsoft GPG keys (a write to the rpm DB), the import fails with
`can't create transaction lock on /var/lib/rpm/.rpm.lock`, every
package then fails its signature check, and the whole module aborts
with `Error: GPG check FAILED`.

### `packages`

Just the prerequisite set. `package_upgrade` is **not** enabled — a
failing upgrade on the base image (e.g. a kernel transaction left over
from image build) silently aborts the entire module, taking the
prerequisite installs with it.

| Package | Why |
|---|---|
| `ca-certificates`, `curl`, `gnupg2` | TLS + downloads. |
| `java-1.8.0-openjdk-headless` | `cycle_server` requires Java 8 specifically. |
| `jq`, `unzip` | Used by `runcmd` and the cc-bootstrap script. |
| `policycoreutils-python-utils` | `semanage`/`restorecon` helpers. |
| `python3`, `python3-pip` | Used by `cc-bootstrap.sh`'s inline json-rewrite helper. |
| **`python3.11`, `python3.11-pip`** | The CycleCloud CLI installer (`install.py`) requires Python ≥ 3.8. Rocky 8's system `python3` is 3.6.8 and the installer aborts with `CycleCloud requires Python 3.8.0 or later, found: 3.6.8`. |

### `write_files`

Materialises four templates onto disk:

| Path | Purpose |
|---|---|
| `/tmp/cyclecloud/account_data.json` | First-boot wizard bypass. Contains the admin user + a `cycleserver.installation.complete=true` flag. `__CCPASSWORD__` / `__CCPUBKEY__` are placeholders that `cc-bootstrap.sh` substitutes from Key Vault. |
| `/tmp/cyclecloud/azure_data.json` | `cyclecloud account create` input. Tells CycleCloud to use managed identity (no application id/secret) and which storage account + container to use as the locker. |
| `/etc/yum.repos.d/azure-cli.repo`, `/etc/yum.repos.d/cyclecloud.repo` | dnf repo definitions pointing at `packages.microsoft.com/yumrepos/{azure-cli,cyclecloud}`. |
| `/usr/local/sbin/cc-bootstrap.sh` | The bash bootstrap, rendered from the `.tftpl` and inlined here. |

### `runcmd`

Where the heavy lifting happens. In order:

1. **Wait for rpm lock to be free.** Polls `fuser /var/lib/rpm/.rpm.lock`
   up to 5 minutes. `bootcmd` already stopped `dnf-makecache`, but
   packagekit or a leftover `dnf-automatic` could still be running.
2. **Pre-import GPG keys** (`rpm --import` of `RPM-GPG-KEY-rockyofficial`
   and `packages.microsoft.com/keys/microsoft.asc`) with up to 10
   retries. Doing this explicitly turns the silent "Public key … not
   installed" cascade into a loud, retriable failure mode.
3. **Defensive `dnf -y install`** of the same prereqs the `packages:`
   module installed. Cheap when they're already present; saves the
   bootstrap when the `packages:` module had a transient mirror failure.
4. `alternatives --set java …` — pin Java 8 as the default JRE.
5. **`dnf -y install azure-cli cyclecloud8`** — the actual product
   install. `cyclecloud8` provisions `/opt/cycle_server/` and the
   `cycle_server` systemd unit.
6. `setenforce 0` — SELinux into permissive for the first boot only.
   `cycle_server` writes files outside the contexts the targeted policy
   allows, and the CLI installer follows the same pattern. The bootstrap
   script flips back to enforcing at stage 7.
7. `/opt/cycle_server/cycle_server await_startup` — blocks until the
   `cycle_server` JVM is listening.
8. **Install the bundled CycleCloud CLI** using `python3.11` explicitly:
   `unzip /opt/cycle_server/tools/cyclecloud-cli.zip` and
   `/usr/bin/python3.11 install.py -y --system --installdir /opt/cycle_server/.cycle`.
   This creates the `/usr/local/bin/cyclecloud` shim that the next stage
   depends on.
9. `/usr/local/sbin/cc-bootstrap.sh` — hand off to the bash bootstrap.

**`firewalld` is not used.** It isn't installed in the base Rocky cloud
image, and the server-subnet NSG already restricts 22/8080 to
VirtualNetwork + the operator-IP list. Adding firewalld would require
another `dnf install` for zero additional protection.

## `cc-bootstrap.sh`

Idempotent: exits 0 immediately if `/var/lib/cc-bootstrap.done` exists.
On failure, writes `/var/lib/cc-bootstrap.failed` and exits non-zero.
All output (stdout + stderr) is tee'd to `/var/log/cc-bootstrap.log`
with `[ISO-8601] stage N: ...` headers.

### Stage 1 — Key Vault fetch

`az login --identity --allow-no-subscriptions`, then two
`az keyvault secret show` calls (admin password, SSH public key) via a
`kv_secret()` helper that retries up to 10 × 15s and flushes the
resolver cache (`resolvectl flush-caches`) between attempts.

**Why the retry:** the Key Vault private endpoint A record can lag
behind the VM's first DNS query (especially on `systemd-resolved`
caches). If the first lookup of `<vault>.vault.azure.net` resolves to
the public endpoint, the vault's default-deny firewall rejects it with
`Client address is not authorized and caller is not a trusted service`.
Flushing between attempts forces a re-query that picks up the private
IP. The VM also has an explicit `depends_on` against
`azurerm_private_endpoint.key_vault` in
[terraform/cyclecloud.tf](../terraform/cyclecloud.tf) so the PE exists
before the VM ever boots — the retry is belt-and-braces for caches.

### Stage 2 — render `account_data.json`

Substitutes `__CCPASSWORD__` / `__CCPUBKEY__` placeholders in the file
cloud-init wrote to `/tmp/cyclecloud/account_data.json`, then
`json.loads` it to validate before writing it back.

### Stage 3 — install + wait for import

`install -m 0640 -o cycle_server …` the rendered JSON into
`/opt/cycle_server/config/data/`. `cycle_server` watches that directory
and renames imported files to `*.imported`; the stage polls for the
rename up to 120 s.

### Stage 4 — wait for the REST layer

`cycle_server await_startup` returns as soon as the JVM is listening,
but `/ui/metadata` isn't ready for another 30–60 s. Polling
`curl http://localhost:8080/ui/metadata` for HTTP 200 (up to 180 s)
avoids a confusing 404 from `cyclecloud initialize`.

### Stage 5 — `cyclecloud initialize`

Runs as the admin user against `http://localhost:8080`. **No trailing
slash on `--url`** — the CLI appends paths like `/ui/metadata`
directly, so a trailing slash yields `http://host:8080//ui/metadata` →
404. HTTP only because the `cyclecloud8` RPM doesn't ship the TLS
keystore that the Marketplace image bundles for 8443.

### Stage 6 — `cyclecloud account create`

Reads `/home/<admin>/azure_data.json` (copied from the cloud-init
template) and registers the Azure subscription as the default account.
Then `cyclecloud locker list` as a sanity check.

### Stage 7 — cleanup

- `setenforce 1` — SELinux back to enforcing.
- `shred -u` the two on-disk credential files.
- `unset CCPASSWORD CCPUBKEY`.
- `touch /var/lib/cc-bootstrap.done`.

## Diagnostics

| Location | Contents |
|---|---|
| `/var/log/cloud-init-output.log` | Everything cloud-init runs (bootcmd + packages + runcmd). Look here first if the bootstrap script never even started. |
| `/var/log/cc-bootstrap.log` | The bash bootstrap only, with stage headers. Look here if cloud-init finished but CycleCloud isn't initialised. |
| `/var/lib/cc-bootstrap.done` | Sentinel: bootstrap completed end-to-end. |
| `/var/lib/cc-bootstrap.failed` | Sentinel: bootstrap failed; the log will show the FATAL exit code. |
| `/opt/cycle_server/jetty/logs/`, `/opt/cycle_server/logs/` | `cycle_server` JVM + Jetty logs. |

### Re-running after a failure

The bash bootstrap is idempotent. After fixing whatever broke:

```bash
sudo rm -f /var/lib/cc-bootstrap.failed /var/lib/cc-bootstrap.done
sudo /usr/local/sbin/cc-bootstrap.sh
```

If cloud-init itself failed (no `cyclecloud8` installed, no `azure-cli`,
etc.), the simplest recovery is `terraform taint
azurerm_linux_virtual_machine.cyclecloud` followed by `terraform apply`
to rebuild the VM. The supporting resources (KV, locker SA, private
endpoints) are stateless from the VM's perspective so a rebuild reuses
them as-is.

## Observed failure modes (now guarded against)

| Symptom in `cloud-init-output.log` | Root cause | Guard |
|---|---|---|
| `can't create transaction lock on /var/lib/rpm/.rpm.lock` followed by `Error: GPG check FAILED` | `dnf-makecache.timer` racing the `packages:` module. | `bootcmd` stops the timer; `runcmd` waits for the lock to be free before any dnf action. |
| `Public key for X is not installed. Failing package is: …` for every package | rpm DB lock contention prevented the GPG key import. | Explicit `rpm --import` of both signing keys with retries, before any `dnf install`. |
| `unzip: command not found` / `python3: can't open … install.py` | `packages:` module aborted mid-way; the `unzip` runcmd then ran with no `unzip` binary, leaving the CycleCloud CLI bundle un-extracted. | Defensive `dnf -y install` of all prereqs at the top of `runcmd`. |
| `CycleCloud requires Python 3.8.0 or later, found: 3.6.8` | Installer invoked with the Rocky 8 system `python3`. | Install `python3.11` from AppStream and invoke `install.py` with `/usr/bin/python3.11` explicitly. |
| `Client address is not authorized and caller is not a trusted service` from `az keyvault secret show` | VM resolved the vault hostname to the public endpoint before the private endpoint's A record was visible. | `depends_on` against `azurerm_private_endpoint.key_vault` on the VM, plus a `kv_secret()` retry loop in the bootstrap that flushes the resolver cache between attempts. |
