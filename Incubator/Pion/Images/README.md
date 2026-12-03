# Pion computer images

The desktop layers Pion’s wallpaper over Noodle Computer’s Ubuntu 24.04 desktop.
The shell uses the same pinned Ubuntu base and Noodle’s standard guest shell scripts.

Build the ARM64 images locally from the repository root.

```sh
docker buildx build --platform linux/arm64 --load \
  -t pion-computer-desktop-image:check \
  -f Incubator/Pion/Images/desktop/Dockerfile Incubator/Pion/Images

docker buildx build --platform linux/arm64 --load \
  --build-context shared=Computer/Images/shared \
  -t pion-computer-shell-image:check \
  -f Incubator/Pion/Images/shell/Dockerfile Incubator/Pion/Images
```

Check both images before publishing.

```sh
for kind in desktop shell; do
  docker run --rm --network none --user 0 --entrypoint /bin/sh \
    "pion-computer-${kind}-image:check" \
    -ec '. /etc/os-release; test "$ID" = ubuntu; test "$VERSION_ID" = 24.04'
  docker run --rm --network none --user 0 --entrypoint /bin/sh \
    "pion-computer-${kind}-image:check" /usr/local/lib/noodle-image-check "$kind"
done
```

## Release

Pion's release workflow builds and tests both images for the same version as the app.
Local builds use Pion’s `latest` image tags once they have been published.
The signed release app uses the two versioned image tags. Its download and update feed are
published only after both tags pass an anonymous registry check.

On the first release, GitHub Container Registry creates new packages as private.
Set both Pion image packages to Public in their package settings, then retry the image publication job.
