# Third-party notices

The DDC transport selection and HDMI bridge handling in `src/display-brightness.swift`
are adapted from [waydabber/m1ddc](https://github.com/waydabber/m1ddc), commit `04d9497`.

MIT License

Copyright (c) 2021 waydabber

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## File tools

The archive and OpenPGP modules, including the Go helper, are adapted from
[iuxt/Cat](https://github.com/iuxt/Cat/tree/cb1d4937de204e35b03f80aff8a85464d43a9497).
Dog integrates them with its Finder extension, settings and macOS 13 windows.
The GNU GPL v3 text is in `Vendor/Cat-LICENSE` and `Contents/Resources/Cat-LICENSE`.

- The separate 7-Zip 26.06 helper and Windows SFX module are distributed with
  the upstream source archive and license notices, including the unRAR
  restriction, in `Contents/Resources/7zip/`.
- The pigz 2.8 helper uses the system zlib. Its license and source change
  are documented in `Contents/Resources/pigz/`.
- The dog-pgp helper uses ProtonMail/go-crypto, Cloudflare CIRCL,
  golang.org/x/crypto, golang.org/x/sys and the Go runtime. Their licenses
  are in `Contents/Resources/OpenPGP/`.
