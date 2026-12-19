# Publish B-Link to GitHub from Android (Termux)

This source snapshot includes a Git bundle with its `main` branch and the
`v0.4.2-dev` tag. You can publish it from a phone; a desktop computer is not
required.

## 1. Create an empty GitHub repository

1. Open https://github.com/new in your browser and sign in.
2. Name the repository `B-Link`.
3. Choose Private for the initial development snapshot (you can change this later).
4. Leave **Add a README**, **Add .gitignore**, and **Choose a license** unchecked.
5. Create the repository and keep its HTTPS URL, for example
   `https://github.com/YOUR-USERNAME/B-Link.git`.

## 2. Download and publish with Termux

Download `B-Link-v0.4.2-dev.bundle` from this conversation to the phone's
Downloads folder. In Termux:

```sh
pkg update
pkg install git gh
termux-setup-storage
cd ~/storage/downloads
git clone --branch main ./B-Link-v0.4.2-dev.bundle B-Link
cd B-Link
gh auth login
gh auth setup-git
git remote set-url origin https://github.com/YOUR-USERNAME/B-Link.git
git push -u origin main --tags
```

Replace `YOUR-USERNAME` with your GitHub login. The bundle clone already has
an `origin` remote pointing to the local bundle, so `set-url` is required (do
not use `remote add`). `gh auth login` opens GitHub's browser/device flow and
`gh auth setup-git` configures Git credentials. Never paste a personal access
token into chat, source files, or shell history.

## 3. Confirm CI and download the Android APK

After the push, open the repository's **Actions** tab:

- `Native security and transport tests` should run on the new `main` push.
- `Build B-Link Android APK` should run because Android/core source is included.

Download `B-Link-debug-apk` from a successful Android workflow run. This is a
debug APK only. Install it on test devices and validate screen capture, decode,
network behavior, and shutdown before considering a release build.

If a workflow fails, share the run URL or its logs without secrets, pairing
codes, screen recordings, or private device data.
