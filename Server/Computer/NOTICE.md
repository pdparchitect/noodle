# Third-party notices

ncomputerd draws terminals' live views with the Spleen 8x16 font, built into
`Shared/SurfaceEncoding/Sources/CSurfaceEncoding/Font.c` from `spleen-8x16.bdf` of Spleen 2.3.0
(https://github.com/fcambus/spleen), under this licence:

    Copyright (c) 2018-2026, Frederic Cambus
    All rights reserved.

    Redistribution and use in source and binary forms, with or without
    modification, are permitted provided that the following conditions are met:

      * Redistributions of source code must retain the above copyright
        notice, this list of conditions and the following disclaimer.

      * Redistributions in binary form must reproduce the above copyright
        notice, this list of conditions and the following disclaimer in the
        documentation and/or other materials provided with the distribution.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
    AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
    IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
    ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS
    BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
    CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
    SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
    INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
    CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
    ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
    POSSIBILITY OF SUCH DAMAGE.

It links to libjpeg-turbo (https://libjpeg-turbo.org, IJG and BSD 3-Clause) for
previews.

The file helper it runs in Desktop and Shell computers, `linux-guest/noodle-files`, is built with Go and carries Go's
standard library (BSD 3-Clause, https://go.dev), whose licence is in `licenses/go.txt`.

Noodle Server Computer's download carries the libraries ncomputerd and its clients link that a Linux machine may
lack, in `lib/`, with each one's licence in `licenses/`. It also carries what computers run on, in `runtime/`, with
each licence in `runtime/licenses/`: QEMU (GPL version 2, https://www.qemu.org), swtpm and libtpms (BSD 3-Clause,
https://github.com/stefanberger), edk2's firmware (BSD-2-Clause-Patent, https://github.com/tianocore/edk2), on Arm
its ArmVirtQemu with our framebuffer patch and on x86_64 the OVMF in QEMU's release, on Arm Cloud Hypervisor (Apache
2.0 and BSD 3-Clause, https://www.cloudhypervisor.org), on arm64, in `runtime/macos/`, reims-vgpu's QEMU and
reims-ctl (GPL version 2 or later, or LGPL version 3 or later, https://github.com/steelbrain/reims-vgpu) and
Ambrosia's firmware (https://github.com/steelbrain/ambrosia) for macOS computers, and the libraries they link. The source of each, the QEMU
release, reims-vgpu at the commit it is built from with the patch it is built with, and every library's Ubuntu
source package, is published with every release beside the download, as
`Noodle-Server-Computer-linux-ARCH-sources.tar.gz`; what is built from a pinned tag is named in
`Runtime/build-runtime.sh` and `Firmware/build-firmware.sh`.

ncomputerd encodes live views with OpenH264 Video Codec provided by Cisco Systems, Inc. It is built with
openh264 2.7.0's headers (`Shared/SurfaceEncoding/Sources/CSurfaceEncoding/openh264`, from https://github.com/cisco/openh264), under
this licence:

    Copyright (c) 2013, Cisco Systems
    All rights reserved.

    Redistribution and use in source and binary forms, with or without
    modification, are permitted provided that the following conditions
    are met:

       * Redistributions of source code must retain the above copyright
         notice, this list of conditions and the following disclaimer.

       * Redistributions in binary form must reproduce the above copyright
         notice, this list of conditions and the following disclaimer in
         the documentation and/or other materials provided with the
         distribution.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
    "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
    LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS
    FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
    COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
    INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING,
    BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
    LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
    CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
    LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
    ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
    POSSIBILITY OF SUCH DAMAGE.

ncomputerd does not include Cisco's library: it downloads Cisco's own build from Cisco the first time someone
watches a computer, and `openh264: false` in ncomputerd.yaml keeps it from downloading or using it. That build
comes under Cisco's licence for it, reproduced here as it asks:

    -------------------------------------------------------
    About The Cisco-Provided Binary of OpenH264 Video Codec
    -------------------------------------------------------

    Cisco provides this program under the terms of the BSD license.  

    Additionally, this binary is licensed under Cisco’s AVC/H.264 Patent Portfolio License from MPEG LA, at no cost to you, provided that the requirements and conditions shown below in the AVC/H.264 Patent Portfolio sections are met.  

    As with all AVC/H.264 codecs, you may also obtain your own patent license from MPEG LA or from the individual patent owners, or proceed at your own risk.  Your rights from Cisco under the BSD license are not affected by this choice.  

    For more information on the OpenH264 binary licensing, please see the OpenH264 FAQ found at http://www.openh264.org/faq.html#binary 

    A corresponding source code to this binary program is available under the same BSD terms, which can be found at http://www.openh264.org

    -----------
    BSD License
    -----------

    Copyright © 2014 Cisco Systems, Inc.

    All rights reserved.

    Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

    1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

    2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

    THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS “AS IS” AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

    -----------------------------------------
    AVC/H.264 Patent Portfolio License Notice
    -----------------------------------------

    The binary form of this Software is distributed by Cisco under the AVC/H.264 Patent Portfolio License from MPEG LA, and is subject to the following requirements, which may or may not be applicable to your use of this software: 

    THIS PRODUCT IS LICENSED UNDER THE AVC PATENT PORTFOLIO LICENSE FOR THE PERSONAL USE OF A CONSUMER OR OTHER USES IN WHICH IT DOES NOT RECEIVE REMUNERATION TO (i) ENCODE VIDEO IN COMPLIANCE WITH THE AVC STANDARD (“AVC VIDEO”) AND/OR (ii) DECODE AVC VIDEO THAT WAS ENCODED BY A CONSUMER ENGAGED IN A PERSONAL ACTIVITY AND/OR WAS OBTAINED FROM A VIDEO PROVIDER LICENSED TO PROVIDE AVC VIDEO.  NO LICENSE IS GRANTED OR SHALL BE IMPLIED FOR ANY OTHER USE.  ADDITIONAL INFORMATION MAY BE OBTAINED FROM MPEG LA, L.L.C. SEE HTTP://WWW.MPEGLA.COM

    Accordingly, please be advised that content providers and broadcasters using AVC/H.264 in their service may be required to obtain a separate use license from MPEG LA, referred to as "(b) sublicenses" in the SUMMARY OF AVC/H.264 LICENSE TERMS from MPEG LA found at http://www.openh264.org/mpegla

    ---------------------------------------------
    AVC/H.264 Patent Portfolio License Conditions
    ---------------------------------------------

    In addition, the Cisco-provided binary of this Software is licensed under Cisco's license from MPEG LA only if the following conditions are met:

    1. The Cisco-provided binary is separately downloaded to an end user’s device, and not integrated into or combined with third party software prior to being downloaded to the end user’s device;

    2. The end user must have the ability to control (e.g., to enable, disable, or re-enable) the use of the Cisco-provided binary;

    3. Third party software, in the location where end users can control the use of the Cisco-provided binary, must display the following text:

           "OpenH264 Video Codec provided by Cisco Systems, Inc."

    4.  Any third-party software that makes use of the Cisco-provided binary must reproduce all of the above text, as well as this last condition, in the EULA and/or in another location where licensing information is to be presented to the end user.  



                              v1.0
