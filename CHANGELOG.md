## 1.2.3+yaash.6

* Android 12 and newer: location is no longer asked for or needed to list
  paired devices. Android 11 and older are unchanged.

## 1.2.3+yaash.5

* iPhone: faster printing. Where the printer allows it, only every fourth
  piece of data waits for the printer's confirmation, instead of every one.

## 1.2.3+yaash.4

* iPhone: the plugin now prints over Bluetooth Low Energy (it was an empty
  stub). It looks for nearby printers, so no pairing in Settings is needed.
* BluetoothDevice.isPrinter: on iPhone, whether a nearby device looks like a
  printer.

## 1.2.3+yaash.3

* Android: data is sent on a background thread, in order. Before, it was
  sent on the main thread, so a printer that stopped taking data froze the
  whole app.
* Android: new abort(), which closes the connection at once without waiting
  for unsent data.

## 1.2.3+yaash.2

* Android build file updated for Android Gradle plugin 8 and 9: namespace
  set, package attribute removed from the manifest, compileSdk 36,
  minSdk 21, Java 17, lint block, old AGP 3.5.4 buildscript removed.
* Removed the unused pre-AndroidX multidex dependency and
  zxing-android-embedded; QR bitmaps are now drawn by the plugin itself.

## 1.2.3+yaash.1

Changes by Yaash (yaash.co.in) to version 1.2.3:

* Printer replies (onRead) are delivered on the main thread. Before, they
  were sent from a background thread, which crashes the app.
* The read loop keeps running when nothing is listening, instead of
  stopping for good.
* Replies are decoded byte-for-byte (ISO-8859-1), so status bytes arrive
  unchanged.
* A failed write is reported as an error (write_error) instead of being
  ignored and returning success.

## 1.2.3
* demonstrate using enum for readability
* drawer pin by erica
* fix bug on ios

## 1.2.2
* upgrading gradle

## 1.2.1
* fix android 12 permission

## 1.2.0
* fix web build issue

## 1.1.9
* fix bluetooth listener not working, add additional bluetooth state info, add get connected device function
* Issue #123 fix - app will now automatically disconnect if device is turned off
  thanks to knight-dev

## 1.1.8
* Fix bug on ios build

## 1.1.7

* dartdoc comments and Dart formatter

## 1.1.6

* Add print3Column method
* Add print4Column method
* Support format string

## 1.1.5

* Migrate to Android embedding v2

## 1.1.4

* Fix Error Null-Safety

## 1.1.3

* Fix Cast Error on getBondedDevices

## 1.1.2

* Migrate to null-safety

## 1.1.1

* Support different charset in print methods, thanks to danilof

## 1.1.0

* Add print image bytes method, thanks to mvanvu

## 1.0.9

* Avoiding activity null pointer, thanks to wmattei

## 1.0.8

* fix crash with "Methods marked with @UiThread must be executed on the main thread, thanks to ricardochen

## 1.0.7

* change documentation

## 1.0.6

* add size to printleftright

## 1.0.5

* fix bug

## 1.0.4

* fix bug

## 1.0.3

* Add print left + right

## 1.0.2

* Add Endline in QRCODE

## 1.0.1

* Add Doc.

## 1.0.0

* initial release.
