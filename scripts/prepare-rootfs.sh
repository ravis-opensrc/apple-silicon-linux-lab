#!/bin/bash
set -euo pipefail
rootfs_name=$1
rootfs_arch=${2:-aarch64}
extra_pkgs=${3:-}
version=3.24.4

aarch64_file="alpine-minirootfs-$version-aarch64.tar.gz"
aarch64_sha=4b14c18f7e90a063b61462ea1462a5732c154bf6adad594974fe6487cd98a8de
aarch64_url="https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/aarch64/$aarch64_file"

x86_64_file="alpine-minirootfs-$version-x86_64.tar.gz"
x86_64_sha=cdaa38cb8de3537967ee5b6c9b6cd00cc962da2b018e6eea48696bb274923012
x86_64_url="https://dl-cdn.alpinelinux.org/alpine/v3.24/releases/x86_64/$x86_64_file"

download_tarball() {
  local file=$1 sha=$2 url=$3
  if [[ ! -f "$file" ]]; then
    curl -fL --retry 3 "$url" -o "$file.part"
    mv "$file.part" "$file"
  fi
  echo "$sha  $file" | sha256sum -c -
}

mkdir -p /work/rootfs-cache
cd /work/rootfs-cache

case "$rootfs_arch" in
  aarch64)
    file=$aarch64_file
    download_tarball "$aarch64_file" "$aarch64_sha" "$aarch64_url"
    ;;
  x86_64)
    file=$x86_64_file
    download_tarball "$x86_64_file" "$x86_64_sha" "$x86_64_url"
    ;;
  *)
    echo "Unsupported rootfs_arch: $rootfs_arch" >&2
    exit 1
    ;;
esac

work_tmp=$(mktemp -d /work/rootfs.XXXXXX)
trap 'rm -rf "$work_tmp"' EXIT

base_pkgs="alpine-base bash python3 iproute2 procps util-linux util-linux-misc openssh"
host_arch=$(uname -m)

if [[ "$rootfs_arch" == "$host_arch" ]]; then
  root="$work_tmp/root"
  mkdir -p "$root"
  tar -xzf "$file" -C "$root"
  cp /etc/resolv.conf "$root/etc/resolv.conf"
  if ! grep -q '/community' "$root/etc/apk/repositories"; then
    sed 's|/main$|/community|' "$root/etc/apk/repositories" >> "$root/etc/apk/repositories"
  fi
  # shellcheck disable=SC2086
  chroot "$root" /sbin/apk add --no-cache $base_pkgs $extra_pkgs
else
  # Cross-arch rootfs: run native host Alpine apk with --root /target --arch <rootfs_arch>
  if [[ "$host_arch" == aarch64 ]]; then
    download_tarball "$aarch64_file" "$aarch64_sha" "$aarch64_url"
    host_file=$aarch64_file
  else
    download_tarball "$x86_64_file" "$x86_64_sha" "$x86_64_url"
    host_file=$x86_64_file
  fi
  apk_host="$work_tmp/apk-host"
  root="$apk_host/target"
  mkdir -p "$apk_host" "$root"
  tar -xzf "$host_file" -C "$apk_host"
  tar -xzf "$file" -C "$root"
  cp /etc/resolv.conf "$apk_host/etc/resolv.conf"
  cp /etc/resolv.conf "$root/etc/resolv.conf"
  if ! grep -q '/community' "$root/etc/apk/repositories"; then
    sed 's|/main$|/community|' "$root/etc/apk/repositories" >> "$root/etc/apk/repositories"
  fi
  # shellcheck disable=SC2086
  chroot "$apk_host" /sbin/apk --root /target --arch "$rootfs_arch" --no-scripts add --no-cache $base_pkgs $extra_pkgs
fi

install -m 755 /lab/scripts/guest-init.sh "$root/sbin/lab-init"
install -d -m 700 "$root/root/.ssh"
install -m 600 /artifacts/ssh/id_ed25519.pub "$root/root/.ssh/authorized_keys"
cat > "$root/etc/ssh/sshd_config" <<'CONFIG'
Port 22
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AuthorizedKeysFile .ssh/authorized_keys
Subsystem sftp internal-sftp
CONFIG
printf 'nameserver 10.0.2.3\n' > "$root/etc/resolv.conf"
mkdir -p "$root/sys" "$root/proc" "$root/dev" "$root/run" "$root/mnt/src" "$root/lib/modules"
truncate -s 2G "/artifacts/$rootfs_name.new"
mkfs.ext4 -q -F -L linux-lab -d "$root" "/artifacts/$rootfs_name.new"
mv "/artifacts/$rootfs_name.new" "/artifacts/$rootfs_name"
