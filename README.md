# Copilot usage widget

Copilot usage monitors for Windows and Android, backed by GitHub's AI credit usage API.

## Projects

- [`windows/`](windows/) - Always-on-top PowerShell/WPF desktop widget.
- [`android/`](android/) - Native Android app and home-screen widget.

Both apps require a fine-grained GitHub token with read-only **Plan** account access. Tokens remain local to each device and are not part of this repository.

## Windows

Run the setup instructions in [windows/README.md](windows/README.md).

## Android

Open `android/` in Android Studio and follow [android/README.md](android/README.md).

## Security

The repository contains no GitHub tokens, usage caches, or personal account data. Runtime data is created only on the machine or phone running an app.
