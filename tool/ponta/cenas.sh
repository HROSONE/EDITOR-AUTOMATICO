#!/bin/bash
# Vídeos, foto e voz de mentira para o teste no emulador.
set -euo pipefail
t=$1; mkdir -p "$t/telas"; here=$(cd "$(dirname "$0")/.." && pwd)
text='Um homem segurou um espirro e rasgou a própria garganta. Ele tapou o nariz, fechou a boca e a pressão não teve para onde ir. Os médicos disseram que isso é raro.'
python3 $here/teste_do_motor/fala.py $t/fala.wav $t/fala.json "$text"
python3 $here/ponta/pausas.py $t
erros='Um homem segurou um espirro e rasgou a própria garganta. Ele tapou o nariz com força, fechou a boca e a pressão não teve para onde ir. A dor foi muito, muito forte. Os médicos disseram que isso é raro.'
python3 $here/teste_do_motor/fala.py $t/fala2.wav $t/fala2.json "$erros"
python3 $here/ponta/repete.py $t
cd $t
ff() { ffmpeg -v error -y "$@"; }
ff -i com_pausas.wav -c:a aac -b:a 128k "narracao teste.m4a"
ff -f lavfi -i sine=500:d=40 -c:a aac "musica teste.m4a"
ff -f lavfi -i color=c=0x305070:s=360x640:r=30 -i com_erros.wav -shortest -c:v libx264 -pix_fmt yuv420p -c:a aac video_errado.mp4
ff -f lavfi -i color=c=0x305070:s=1280x720:r=30 -i com_pausas.wav -shortest -c:v libx264 -pix_fmt yuv420p -c:a aac vt.mp4
ff -display_rotation 90 -i vt.mp4 -c copy video_teste.mp4
# Como um celular grava em pé: a imagem fica deitada no arquivo, com um aviso para girar.
ff -f lavfi -i "color=0xB03030:s=1920x1080:r=30:d=6,drawbox=x=0:y=0:w=960:h=1080:c=0x601010:t=fill,drawbox=x='mod(t*300,1700)':y=500:w=120:h=120:c=white:t=fill" \
  -f lavfi -i sine=300:d=6 -c:v libx264 -pix_fmt yuv420p -c:a aac deitado.mp4
ff -display_rotation 90 -i deitado.mp4 -c copy "cena um.mp4"
ff -f lavfi -i "color=0x208040:s=1280x720:r=60:d=5,drawbox=x='mod(t*200,1100)':y=300:w=90:h=90:c=white:t=fill" \
  -f lavfi -i sine=600:d=5 -c:v libx265 -tag:v hvc1 -pix_fmt yuv420p -c:a aac "cena dois.mp4"
ff -f lavfi -i "color=0x2040A0:s=3000x4000,drawbox=x=0:y=0:w=3000:h=2000:c=0x102050:t=fill" -frames:v 1 "foto tres.jpg"
ff -f lavfi -i "color=0xF0C020:s=600x600" -frames:v 1 "camada.png"
ls -la
