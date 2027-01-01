Document that tests must not use file permissions to cause a failure, because cloud sessions run as root.

Suggested content:

> Cloud sessions run as root, which ignores file permissions. Don't use `chmod` to make a read, write or push fail in a test: it has no effect as root. Move the file or remote away, or use a mock that exits non-zero. Also assert that the failure happened, so the test can't pass without exercising it.

Target documents: the Testing section of `CLAUDE.md`, or the Environment section of `docs/setup/cloud-session-tests.md`.
