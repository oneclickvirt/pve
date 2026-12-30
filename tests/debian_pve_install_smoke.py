#!/usr/bin/env python3
"""Install the supported PVE release on a disposable Debian cloud VM."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.request
import uuid


RELEASES = {
    "10": ("buster", "6"),
    "11": ("bullseye", "7"),
    "12": ("bookworm", "8"),
    "13": ("trixie", "9"),
}


def validate_release_pair(debian_version, major):
    suite, expected_major = RELEASES[debian_version]
    if major != expected_major:
        raise ValueError(
            f"Debian {debian_version} ({suite}) is paired with PVE {expected_major}, not PVE {major}"
        )
    return suite


def run(command, *, timeout=600, check=True, **kwargs):
    return subprocess.run(command, check=check, timeout=timeout, **kwargs)


def download(url, destination):
    last_error = None
    for attempt in range(4):
        try:
            request = urllib.request.Request(
                url, headers={"User-Agent": "oneclickvirt-pve-installer-smoke/1"}
            )
            with urllib.request.urlopen(request, timeout=120) as response:
                with destination.open("wb") as target:
                    shutil.copyfileobj(response, target)
            return
        except Exception as error:  # Retry transient public network failures.
            last_error = error
            destination.unlink(missing_ok=True)
            if attempt < 3:
                time.sleep(2**attempt)
    raise RuntimeError(f"Unable to download {url}: {last_error}")


def verify_debian_image(suite, version, folder):
    image_name = f"debian-{version}-genericcloud-amd64.qcow2"
    base_url = f"https://cloud.debian.org/images/cloud/{suite}/latest/"
    image = folder / image_name
    checksums = folder / "SHA512SUMS"
    download(base_url + "SHA512SUMS", checksums)
    download(base_url + image_name, image)

    expected = []
    for line in checksums.read_text(errors="replace").splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[1].lstrip("*./") == image_name:
            expected.append(fields[0])
    with image.open("rb") as source:
        actual = hashlib.file_digest(source, "sha512").hexdigest()
    if expected != [actual]:
        raise RuntimeError(f"Debian {version} cloud image checksum mismatch")
    return image


def generate_key(folder, name):
    key = folder / name
    run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)])
    return key


def unused_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


def tail(path, limit=12000):
    try:
        with path.open("rb") as stream:
            stream.seek(0, os.SEEK_END)
            size = stream.tell()
            stream.seek(max(0, size - limit))
            return stream.read().decode("utf-8", errors="replace")
    except OSError:
        return "<serial log unavailable>"


def ssh_args(client_key, known_hosts, port):
    return [
        "-p",
        str(port),
        "-i",
        str(client_key),
        "-o",
        "IdentitiesOnly=yes",
        "-o",
        "BatchMode=yes",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        f"UserKnownHostsFile={known_hosts}",
        "-o",
        "ConnectTimeout=8",
        "-o",
        "ServerAliveInterval=30",
        "-o",
        "ServerAliveCountMax=4",
    ]


def installer_runner(major):
    lines = [
        "#!/usr/bin/env bash",
        "set +e",
        "exec > >(tee /var/log/pve-host-install-smoke.log /dev/ttyS0) 2>&1",
        f"echo 'PVE_HOST_INSTALL_SMOKE_BEGIN major={major}'",
        "stage_dir=/var/lib/pve-install-smoke",
        "reboot_marker=$stage_dir/rebooted-after-first-pass",
        "mkdir -p \"$stage_dir\"",
        "if [[ ! -e \"$reboot_marker\" ]]; then",
        "  PVE_MAIN_INTERFACE=\"$(ip -o -4 addr show scope global | awk '{gsub(/:/, \"\", $2); print $2; exit}')\"",
        '  if [[ -z "$PVE_MAIN_INTERFACE" ]]; then echo "PVE_HOST_INSTALL_SMOKE=FAIL no IPv4 interface"; echo "PVE_HOST_INSTALL_EXIT=2"; sync; systemctl poweroff; exit 2; fi',
        "  export CN=false WITHOUTCDN=true noninteractive=true FORCE_INSTALL=true",
        "  export USE_PRIVATE_IP=true PVE_HOSTNAME=pveinstallsmoke PVE_INSTALL_CEPH=false",
        "  export PVE_MAIN_INTERFACE",
        "  bash /tmp/install_pve.sh",
        "  result=$?",
        '  if [[ "$result" -ne 0 || ! -f /usr/local/bin/reboot_pve.txt ]]; then',
        '    if [[ "$result" -eq 0 ]]; then result=6; fi',
        '    echo "PVE_HOST_INSTALL_SMOKE=FAIL first installer pass exit=$result"',
        '    echo "PVE_HOST_INSTALL_EXIT=$result"',
        "    sync",
        "    systemctl poweroff",
        '    exit "$result"',
        "  fi",
        "  touch \"$reboot_marker\"",
        "  echo 'PVE_HOST_INSTALL_SMOKE_REBOOTING_AFTER_FIRST_PASS=true'",
        "  sync",
        "  systemctl reboot",
        "  sleep infinity",
        "fi",
        "echo 'PVE_HOST_INSTALL_SMOKE_SECOND_PASS=true'",
        "bash /tmp/install_pve.sh",
        "result=$?",
        'if [[ "$result" -eq 0 ]]; then',
        '  version_output="$(pveversion 2>&1)"',
        '  printf \'%s\\n\' "$version_output"',
        f'  if [[ "$version_output" != pve-manager/{major}.* ]]; then echo "PVE_HOST_INSTALL_SMOKE=FAIL unexpected PVE major"; result=3; fi',
        '  for service in pve-cluster pvedaemon pveproxy pvestatd pvescheduler; do systemctl is-active --quiet "$service" || { echo "PVE_HOST_INSTALL_SMOKE=FAIL service $service"; result=4; break; }; done',
        '  if [[ "$result" -eq 0 ]] && ! curl -kfsS --connect-timeout 3 --max-time 10 https://127.0.0.1:8006/api2/json/version; then echo "PVE_HOST_INSTALL_SMOKE=FAIL local API not ready"; result=5; fi',
        "fi",
        f'if [[ "$result" -eq 0 ]]; then echo "PVE_HOST_INSTALL_SMOKE=PASS major={major}"; else echo "PVE_HOST_INSTALL_SMOKE=FAIL exit=$result"; fi',
        'echo "PVE_HOST_INSTALL_EXIT=$result"',
        "sync",
        "sleep 5",
        "systemctl poweroff",
        'exit "$result"',
    ]
    return "\n".join(lines) + "\n"


def wait_for_cloud_init(ssh, process, serial_log, qemu_log):
    deadline = time.monotonic() + 1800
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(
                f"Debian VM stopped before SSH became ready (QEMU exit={process.returncode})"
                + "\nQEMU output:\n"
                + tail(qemu_log)
                + "\nGuest serial:\n"
                + tail(serial_log)
            )
        result = run(
            ssh + ["true"],
            timeout=12,
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if result.returncode == 0:
            run(ssh + ["cloud-init status --wait"], timeout=900)
            return
        time.sleep(5)
    raise TimeoutError(
        "Debian cloud guest did not become ready within 30 minutes\nQEMU output:\n"
        + tail(qemu_log)
        + "\nGuest serial:\n"
        + tail(serial_log)
    )


def execute(debian_version, major):
    suite, expected_major = RELEASES[debian_version]
    if major != expected_major:
        raise ValueError(
            f"Debian {debian_version} is tested with PVE {expected_major}, not PVE {major}"
        )
    for executable in ("qemu-img", "qemu-system-x86_64", "cloud-localds", "ssh", "scp"):
        if shutil.which(executable) is None:
            raise RuntimeError(f"Missing test dependency: {executable}")
    if not Path("/dev/kvm").is_char_device():
        raise RuntimeError("KVM is required for the disposable Debian install test")

    with tempfile.TemporaryDirectory(prefix=f"pve-install-debian{debian_version}-") as temporary:
        folder = Path(temporary)
        base_image = verify_debian_image(suite, debian_version, folder)
        disk = folder / "guest.qcow2"
        run(
            [
                "qemu-img",
                "create",
                "-f",
                "qcow2",
                "-F",
                "qcow2",
                "-b",
                str(base_image),
                str(disk),
                "64G",
            ]
        )
        client_key = generate_key(folder, "client-key")
        host_key = generate_key(folder, "host-key")
        port = unused_port()
        known_hosts = folder / "known_hosts"
        host_public = host_key.with_suffix(".pub").read_text().strip()
        known_hosts.write_text(f"[127.0.0.1]:{port} {host_public}\n")

        user_data = {
            "disable_root": False,
            "ssh_pwauth": False,
            "ssh_keys": {
                "ed25519_private": host_key.read_text(),
                "ed25519_public": host_public,
            },
            "users": [
                "default",
                {
                    "name": "pve-test",
                    "groups": ["sudo"],
                    "sudo": "ALL=(ALL) NOPASSWD:ALL",
                    "shell": "/bin/bash",
                    "ssh_authorized_keys": [
                        client_key.with_suffix(".pub").read_text().strip()
                    ],
                },
            ],
        }
        (folder / "user-data").write_text("#cloud-config\n" + json.dumps(user_data))
        (folder / "meta-data").write_text(
            f"instance-id: pve-install-{uuid.uuid4().hex}\nlocal-hostname: pve-install-smoke\n"
        )
        seed = folder / "seed.img"
        run(
            [
                "cloud-localds",
                str(seed),
                str(folder / "user-data"),
                str(folder / "meta-data"),
            ]
        )
        serial_log = folder / "serial.log"
        qemu_log = folder / "qemu.log"
        ssh = (
            ["ssh"]
            + ssh_args(client_key, known_hosts, port)
            + ["pve-test@127.0.0.1"]
        )
        scp = [
            "scp",
            "-P",
            str(port),
            "-i",
            str(client_key),
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            "BatchMode=yes",
            "-o",
            "StrictHostKeyChecking=yes",
            "-o",
            f"UserKnownHostsFile={known_hosts}",
            "-o",
            "ConnectTimeout=8",
        ]
        qemu = [
            "qemu-system-x86_64",
            "-machine",
            "q35,accel=kvm",
            "-cpu",
            "host",
            "-m",
            "6144",
            "-smp",
            "4",
            "-display",
            "none",
            "-serial",
            f"file:{serial_log}",
            "-monitor",
            "none",
            "-drive",
            f"file={disk},if=virtio,format=qcow2",
            "-drive",
            f"file={seed},if=virtio,format=raw,readonly=on",
            "-netdev",
            f"user,id=net0,hostfwd=tcp:127.0.0.1:{port}-:22",
            "-device",
            "virtio-net-pci,netdev=net0",
            "-object",
            "rng-random,id=rng0,filename=/dev/urandom",
            "-device",
            "virtio-rng-pci,rng=rng0",
        ]
        print(
            f"Starting Debian {debian_version} ({suite}) guest for supported PVE {major} installation",
            flush=True,
        )
        qemu_output = qemu_log.open("wb")
        process = subprocess.Popen(
            ["sudo", "-n"] + qemu,
            stdin=subprocess.DEVNULL,
            stdout=qemu_output,
            stderr=subprocess.STDOUT,
        )
        try:
            wait_for_cloud_init(ssh, process, serial_log, qemu_log)
            print("Debian cloud-init completed with verified ephemeral SSH host key")
            installer = Path("scripts/install_pve.sh").resolve()
            guest_runner = folder / "run-install-smoke.sh"
            guest_runner.write_text(installer_runner(major))
            guest_runner.chmod(0o755)
            run(scp + [str(installer), "pve-test@127.0.0.1:/tmp/install_pve.sh"])
            run(
                scp
                + [
                    str(guest_runner),
                    "pve-test@127.0.0.1:/tmp/run-install-smoke.sh",
                ]
            )
            service = folder / "pve-install-smoke.service"
            service.write_text(
                "[Unit]\n"
                "Description=Temporary OneClickVirt PVE installer integration test\n"
                "After=network-online.target\n"
                "Wants=network-online.target\n\n"
                "[Service]\n"
                "Type=oneshot\n"
                "ExecStart=/bin/bash /tmp/run-install-smoke.sh\n"
                "TimeoutStartSec=100min\n\n"
                "[Install]\n"
                "WantedBy=multi-user.target\n"
            )
            run(
                scp
                + [
                    str(service),
                    "pve-test@127.0.0.1:/tmp/pve-install-smoke.service",
                ]
            )
            run(
                ssh
                + [
                    "sudo install -m 0644 /tmp/pve-install-smoke.service /etc/systemd/system/pve-install-smoke.service && "
                    "sudo systemctl daemon-reload && sudo systemctl enable pve-install-smoke.service && "
                    "sudo systemctl start --no-block pve-install-smoke.service"
                ]
            )

            deadline = time.monotonic() + 5400
            while process.poll() is None and time.monotonic() < deadline:
                if "PVE_HOST_INSTALL_EXIT=" in tail(serial_log):
                    break
                time.sleep(10)
            log = tail(serial_log)
            if process.poll() is None:
                if "PVE_HOST_INSTALL_EXIT=" not in log:
                    raise TimeoutError(
                        f"Debian {debian_version} PVE {major} installation exceeded 90 minutes\n{log}"
                    )
                process.terminate()
                try:
                    process.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)
            log = tail(serial_log)
            print(log, flush=True)
            if (
                f"PVE_HOST_INSTALL_SMOKE=PASS major={major}" not in log
                or "PVE_HOST_INSTALL_EXIT=0" not in log
            ):
                raise RuntimeError(
                    f"Debian {debian_version} PVE {major} host installation failed\n{log}"
                )
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)
            qemu_output.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("debian", choices=sorted(RELEASES))
    parser.add_argument("pve", choices=["6", "7", "8", "9"])
    args = parser.parse_args()
    try:
        validate_release_pair(args.debian, args.pve)
    except ValueError as error:
        parser.error(str(error))
    execute(args.debian, args.pve)


if __name__ == "__main__":
    main()
