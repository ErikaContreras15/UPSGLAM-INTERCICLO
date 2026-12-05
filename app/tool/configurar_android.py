"""configurar_android.py — ajusta el AndroidManifest que genera 'flutter create'.

  - permiso INTERNET (la versión release no lo trae por defecto)
  - permiso CAMERA (cámara integrada en la pantalla Procesar)
  - usesCleartextTraffic: permite http:// hacia la laptop servidor en la red local
    (Android bloquea http sin cifrar desde la versión 9)
  - nombre visible de la app: UPSGlam
Uso (dentro de app/):  python3 tool/configurar_android.py
"""
import re
import sys

RUTA = "android/app/src/main/AndroidManifest.xml"
try:
    xml = open(RUTA, encoding="utf-8").read()
except FileNotFoundError:
    sys.exit(f"No existe {RUTA}: ejecute primero 'flutter create' dentro de app/")

if "android.permission.INTERNET" not in xml:
    xml = xml.replace("<application", '<uses-permission android:name="android.permission.INTERNET"/>\n    <application', 1)
if "android.permission.CAMERA" not in xml:
    xml = xml.replace("<application", '<uses-permission android:name="android.permission.CAMERA"/>\n    <application', 1)
if "usesCleartextTraffic" not in xml:
    xml = xml.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
xml = re.sub(r'android:label="[^"]*"', 'android:label="UPSGlam"', xml, count=1)

open(RUTA, "w", encoding="utf-8").write(xml)
print("AndroidManifest.xml listo: INTERNET, CAMERA, http en red local y nombre UPSGlam")
