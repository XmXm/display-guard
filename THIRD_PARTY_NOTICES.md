# Third-Party Notices

DisplayGuard is released under the [MIT License](LICENSE). It includes material derived from the following third-party project.

## Crisp

- Project: [didriksg/Crisp](https://github.com/didriksg/Crisp)
- License: MIT
- Used in:
  - `Sources/DisplayGuardCore/CGSModes.swift`: the memory layout (field offsets) of the CGS display mode description struct, and the signatures of the private CoreGraphics functions `CGSGetNumberOfDisplayModes`, `CGSGetDisplayModeDescriptionOfLength` and `CGSConfigureDisplayMode`, as published in Crisp's `Crisp/Crisp-Bridging-Header.h` and `Crisp/Models/DisplayMode.swift`. DisplayGuard uses them to enumerate and switch hidden HiDPI display modes.
  - `Sources/DisplayGuardCore/HiDPIOverride.swift`: the approach for safely writing a display override, as published in Crisp's `Crisp/Models/HiDPIOverrideCommand.swift`. A single authorized shell command receives only validated hex display identifiers and Base64-encoded plist bytes, stages the file with `mktemp` inside the target `/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<vendor>/` directory (not `/tmp`), and moves it into place atomically.
- No other Crisp code is included.

```
MIT License

Copyright (c) 2026 Didrik Galteland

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
```
