# Third-party notices

Noodle Server Browser runs browsers in WPE WebKit 2.54.6 (https://wpewebkit.org), under the GNU Lesser General Public
License version 2.1 and BSD licences, and plays their media and sound through GStreamer (https://gstreamer.freedesktop.org,
LGPL version 2.1) and its plugins. They are in `webkit/`, with the libraries they link that a Linux machine may lack,
and each licence, WebKit's and those of what it builds in among them, is in `licenses/`.

Pango and Cairo draw the tabs and address bar in live views. Their libraries are in `webkit/lib/` and their notices in `licenses/`.

nbrowserd encodes live views with OpenH264 Video Codec provided by Cisco Systems, Inc., which it downloads from Cisco
the first time someone watches; that notice, and those of the font and the libjpeg-turbo it is built with, are in
`licenses/live-views.md`.

The source of each, WebKit's release and every bundled library's Ubuntu source package, is published with every
release beside the download, as `Noodle-Server-Browser-linux-ARCH-sources.tar.gz`.
