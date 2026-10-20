# libcbh provenance

Upstream: https://github.com/rolandlo/libcbh
Revision: 9641c5c3949d8fb210b17dd9aa54455645843696
License: GNU GPL version 2 or later (see LICENSE and source headers).

HOS Board modification: src/cbh_decode_base.h adds a virtual default destructor
for CbhDecoder, allowing safe destruction through base-class pointers.

The separately executed cbh-reader helper is built from this source plus
../../tools/cbh-reader.mm (also GPL-2.0-or-later). The app bundle includes these
sources and the build script under Contents/Resources/ChessBaseSource. Run
`bash tools/build-cbh-reader.sh` there with the macOS Xcode command-line tools
to rebuild the helper. No source database is modified by the importer.

Tests/Fixtures/CBH contains the corresponding upstream test databases and PGN
references, copied from gtest at the same revision, under the same license.
