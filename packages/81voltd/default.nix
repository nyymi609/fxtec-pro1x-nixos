# 81voltd (postmarketOS): the IMS data service a Qualcomm modem asks the host for.
# The modem's own IMS stack asks over QRTR (service 770) for a data connection on
# its IMS APN; 81voltd opens it through ModemManager. Without it the modem logs
# "IMS PDN cannot be brought up on AP" and stays off VoLTE.
{ lib, stdenv, fetchFromGitLab, meson, ninja, pkg-config, glib, libqmi, modemmanager, qrtr }:

stdenv.mkDerivation {
  pname = "81voltd";
  version = "1.2.0-unstable-4192511";

  src = fetchFromGitLab {
    domain = "gitlab.postmarketos.org";
    owner = "modem";
    repo = "81voltd";
    rev = "41925112e6075cc6bde66d7ea36b2074e6f605bd";
    hash = "sha256-CK6YhCGEfS6cRAyCJJ6bBkPBI7OHEjYkTby39sHKbOQ=";
  };

  nativeBuildInputs = [ meson ninja pkg-config ];
  buildInputs = [ glib libqmi modemmanager qrtr ];

  meta = {
    description = "IMS data service for Qualcomm modems over QRTR (VoLTE)";
    homepage = "https://gitlab.postmarketos.org/modem/81voltd";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
    mainProgram = "81voltd";
  };
}
