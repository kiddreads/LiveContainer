# Notices for the "Built in" JIT enabler

LiveContainer is free software under the GNU AGPL-3.0 (see LICENSE). The "Built in" JIT enabler
(JITKit/, LiveContainer/LCBuiltInJIT.*, LiveContainerSwiftUI/JIT/) includes or follows:

## Blockintouch — AGPL-3.0
JITKit/ is copied unchanged from Blockintouch (https://github.com/kiddreads/blockintouch), as are
the RemotePairing port lookup and developer disk image download in
LiveContainerSwiftUI/JIT/LCBuiltInJITDevice.swift.

## StikDebug — AGPL-3.0
https://github.com/StephenDev0/StikDebug: the TXM device rule, the port lookup over Bonjour, the
developer disk image choice and source, pinless on-device pairing, and the debugger protocol of
`universal.js` (JITKit/src/serve.rs).

## PocketJ Launcher — GPL-3.0
https://github.com/EricoEC/PocketJLauncher: LiveContainerSwiftUI/JIT/LCBuiltInPairingHost.swift
waits behind Settings as PocketJPairingHost.m does (silent audio and a background task, browsing to
bring up the Local Network question, the code in a notification). Combined here under section 13 of
the GNU GPL and AGPL.

## Developer Disk Image
Downloaded on demand from https://github.com/doronz88/DeveloperDiskImage. It is Apple's and is not
shipped with LiveContainer.

## idevice — MIT
JITKit links https://github.com/jkcoxson/idevice, pinned in JITKit/Cargo.toml.

    Copyright 2026 Jackson Coxson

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
