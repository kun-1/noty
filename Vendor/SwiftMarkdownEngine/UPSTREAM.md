# SwiftMarkdownEngine vendoring

- Upstream: https://github.com/nodes-app/swift-markdown-engine
- Revision: a832ddc5a1d72aa1c0d11dc2d4dc97ac6c5ecddb
- License: Apache-2.0 (see `LICENSE`)

Noty compiles the core `MarkdownEngine` sources into its app target. Optional
upstream adapters and tests are not included.

Local block-completion changes support typed slash queries, host-defined
aliases, and refreshing the host context before Enter/arrow handling so rapid
typing cannot confirm a stale replacement range. These retain native undo,
document/range validation, IME guards, and code/math exclusions.

Fenced code blocks carry their fill in `.codeBlockFill` instead of
`.backgroundColor`, so a translucent fill is painted once and a line starting
with inline code is not mistaken for a block. `orderedNumberCorrections` exposes
the list numbers the editor draws; copying uses it.
