# Build Notes

This directory describes the FreeBSD image build.

The repo can live anywhere, including Linux. The actual release media build
should run on FreeBSD.

## Step 1: Fetch FreeBSD Source

On the FreeBSD builder:

```sh
cd /path/to/TritonBSD
./build/fetch-freebsd-src.sh
```

This clones the branch configured in `build/triton.env`:

```sh
TRITON_FREEBSD_SRC_BRANCH="releng/15.1"
```

That is the FreeBSD 15.1 release engineering branch. It gives Triton a stable
production base instead of tracking unstable FreeBSD-CURRENT.

## Step 2: Build Stock FreeBSD Media

After source exists:

```sh
./build/build-release.sh
```

This calls FreeBSD's own:

```sh
/bin/sh release/release.sh -c build/triton-release.conf
```

The initial goal is to produce a normal FreeBSD amd64 release image first. Once
that is working, the next script will mount the image and apply
`build/overlay`.

## Step 3: Apply Triton Overlay

The overlay contains static image configuration:

```text
/usr/local/etc/pkg/repos/FreeBSD.conf
/usr/local/share/triton/pkglist
```

For live desktop images, `build/install-installer.sh` installs the stable
`/usr/local/bin/triton-install` entry point, commit-matched Rust UI, fixed model
bridge, shell model, and demo fixture under `/usr/local/libexec/triton` and
`/usr/local/share/triton`. The manual [live-image workflow](../docs/github-actions.md) builds and verifies the installer
from the image build’s checkout before staging it.

The remaining image work includes:

```text
physical hardware validation
broader GPU and Wi-Fi coverage
the destructive installation backend
```

## Latest FreeBSD vs Latest Packages

These are different:

- FreeBSD base: use the latest production release branch, currently
  `releng/15.1`.
- Third-party packages: use the official FreeBSD `latest` pkg repository.

Do not use FreeBSD `main` for TritonBSD unless you intentionally want an
unstable CURRENT-based image.

## Build the live memstick locally

On FreeBSD 15.1 amd64, install Git and Rust. Build the installer as your
regular user, then run the remix as root with the live options.

```sh
./build/build-installer.sh
./build/test-installer-layout.sh
doas env TRITON_WITH_LIVE_DESKTOP=1 TRITON_IMAGE_FLAVOR=live \
    TRITON_IMAGE_SIZE=20G ./build/build-remix-image.sh
```

The output is under `artifacts/`. The desktop commit is pinned in
`build/triton.env` and recorded in the image. To use your local
`~/triton-desktop` checkout on the builder, pass
`TRITON_DESKTOP_SOURCE=/absolute/path/to/triton-desktop` in the same `env`
command. The builder exports its committed `HEAD` by default. Use
`TRITON_DESKTOP_REF` to select a different revision.

The live image starts OpenSSH for the `triton` account with public-key
authentication. Set the workflow dispatch input `ssh_public_key` to your
client's public key, or pass `TRITON_LIVE_SSH_PUBLIC_KEY_FILE=/path/to/key.pub`
when building locally. You can also append your public key to
`~/.ssh/authorized_keys` in the live console using `umask 077` and
`mkdir -p ~/.ssh`. Find the live system's address with `ifconfig` and connect
with `ssh triton@<live-ip>`. The live image generates host keys each boot.

The live build installs FreeBSD Flatpak, Zen Browser, LocalSend, and their
runtimes before compression. They are available offline in the live session.
The image uses a 20 GiB USB layout. During a live boot, the app store is read
from the USB with new writes going to the temporary live home.
