# Licensing & Privacy Policy

This repository is released under the [MIT License](../LICENSE). The MIT license covers our own code; third-party components, bundled anatomy/atlas geometry, example figures depicting external datasets, and institutional logos retain their own terms (see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) and `docs/licenses/`).

## Rules for every contribution

1. **Permissive licences only.** Accept third-party code only under MIT, BSD (2-Clause or 3-Clause), Apache-2.0, ISC, Zlib, CC0-1.0, or similarly permissive licences. Do not add GPL, AGPL, LGPL (linked statically or copied), "non-commercial", or unclear/unlicensed code.
2. **Ports keep the original licence.** A translation of code into another language keeps the licence of the original. Matching MATLAB or Python "line by line" is a port, not an independent implementation. **Naming a GPL source does not make copied code MIT. Such code is written again from the paper, or left out.**
3. **Clean-room reimplementation when only copyleft code exists.** When no permissively licensed reference exists, implement the method strictly from the published paper(s) in a clean session (or by a contributor) that has not read the GPL/non-commercial source code, and document the papers and engineering choices in the file header.
4. **Patent check before adding a new method.** Check for active patents covering any new algorithm before implementing or merging it, and record the result in the pull request description and module header/docs when relevant.
5. **No private or identifiable data.** Never commit participant recordings, names, birth dates, study codes, credentials, signing keys, build outputs, or personal machine paths in code, tests, screenshots, issues, or commit messages. Tests must use synthetic or openly licensed data only.
6. **Complete attribution in the same commit.** Every new third-party source (code, weights, data, or template) must include, in the same commit:
   - a row in `THIRD_PARTY_NOTICES.md` (path, upstream source link, licence, what was taken),
   - the full licence text and copyright notice in `docs/licenses/`, and
   - a `Source: <name> (<licence>), <url>` line in each ported source file.

## Automated enforcement

- Pre-commit hook: `python3 scripts/check_policy.py --staged`
- Release preflight: `bash scripts/preflight_release.sh`
- Continuous integration: `.github/workflows/build.yml` runs `python3 scripts/check_policy.py` on every push and pull request.
- Dart and Rust dependencies are checked against `docs/licenses/dart_packages.md` and `bridge/Cargo.lock` respectively.
