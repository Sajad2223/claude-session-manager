# Claude Session Manager

A native menu-bar utility that watches explicitly selected Claude Code sessions and can resume them after a usage-limit reset. It tracks job state, retry timing and completion conditions for each selected session.

## Getting started

macOS, a compatible Swift toolchain and an independently installed/authenticated Claude Code CLI. Package.swift records the Swift package configuration.

Run from the repository root:

```sh
swift build --scratch-path tmp/build
```

## Project structure

`Sources/` contains the application. `Package.swift` defines the build. `build_app.sh` packages the app; `probe.sh` inspects the local CLI interface.

## Configuration

Use `build_app.sh` to package the menu-bar app, then select the Claude Code sessions to watch. The CLI must already be installed and authenticated. Review the resume and permission options for each selected session.
