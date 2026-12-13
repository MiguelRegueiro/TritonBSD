# Build and download a live image

Run **Build Live Desktop Image** manually from the Actions tab. It builds and
checks the installer and FreeBSD 15.1 amd64 live memstick in a FreeBSD VM. The
workflow uploads the verified image to a GitHub **draft release** without a
Git tag. The release notes record both source commits and the authenticated
download command. Enable **Publish publicly and create a Git tag** when you
want a public prerelease. CI and the image workflow use zero Actions artifact
uploads.

Each release includes `SHA256SUMS` and either one compressed memstick
`TritonBSD-15.1-RELEASE-amd64-live-memstick.img.xz` or numbered parts if the
compressed image exceeds the release asset limit.

For a draft release, use an authenticated GitHub CLI. Pass the release name
shown in the build summary.

```sh
./scripts/download-live-release.sh --draft RELEASE_TAG
```

For a public prerelease, use:

```sh
./scripts/download-live-release.sh RELEASE_TAG
```

Substitute the tag shown on the release page. The downloader verifies the
assets, reassembles split images, and writes the flashable `.img` in
`artifacts/<release-tag>/`. Public release downloads work without a GitHub
login. Add `--boot` for QEMU, or write the verified `.img` to a USB drive of
at least 32 GB with your usual imaging tool.

Use QEMU to check boot, the live shell fallback, and read-only installer disk
discovery. Test Hyprland, Quickshell, graphics, Wi-Fi, sound, and portals on
physical hardware. The live desktop unlock password is `triton`. QEMU can
reach the live shell even when the guest has no DRM/KMS device for Hyprland.
The installer supports previewing an installation plan.
