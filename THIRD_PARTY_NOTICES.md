# Third party notices

## ExifTool

Bundled version: 13.59. Developer: Phil Harvey.

Copyright 2003–2026, Phil Harvey.

ExifTool is free software distributed under the same terms as Perl itself, either the Perl Artistic License or GPL. The bundled source files and [original README](Resources/ExifTool/README) retain their notices.

- [ExifTool website](https://exiftool.org/)
- [Perl licenses](https://dev.perl.org/licenses/)

## Perl

Bundled standalone runtime version: 5.40.2 (arm64, statically linked XS modules, built via `Scripts/build-bundled-perl.sh` from official CPAN source).

Copyright 1987–2025, Larry Wall and the Perl 5 Porters.

Perl 5 is free software dual-licensed under the GNU General Public License (version 1 or later) and the Artistic License 1.0. Photomuri bundles Perl under the Artistic License 1.0 so ExifTool runs without relying on macOS `/usr/bin/perl`.

- [Perl website](https://www.perl.org/)
- [Perl Artistic License 1.0](https://dev.perl.org/licenses/artistic.html)

## GeoNames

The offline city search subset is derived from GeoNames cities15000 and countryInfo data, retrieved October 12, 2026, and modified for Photomuri with selected cities and additional English/Korean aliases.

The data is licensed under Creative Commons Attribution 4.0. See [the bundled attribution](Resources/GeoNames-NOTICE.txt), [GeoNames](https://www.geonames.org/) and [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

Historical time-zone and daylight saving rules are provided by macOS, not a bundled copy of the IANA database in this repository.

## Photomuri

Copyright © 2026 Bosung Kim (BYAstra).

Photomuri's own source code is available for inspection and personal
modification under [LICENSE](LICENSE), not an open-source license.
Personal local copies, modifications, builds, and use are permitted.
Reuse in another project or product and redistribution of the source,
modified versions, or applications require separate written permission,
whether free of charge or for payment.

The notices above apply to their respective third-party components.
Photomuri's terms do not replace or restrict rights granted by those
components' licenses.
