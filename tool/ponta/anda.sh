# anda.sh <saída> <voz>: alguém andando de um lado para o outro numa parede manchada; a cena muda aos 18 s.
ffmpeg -v error -y -f lavfi -i "color=0x5a6a50:s=60x106:r=30:d=18,noise=c0s=60:c0f=0,scale=720:1280:flags=bicubic,format=yuv420p" \
  -f lavfi -i "color=0xd04030:s=12x16:r=30:d=18,noise=c0s=70:c0f=0,scale=150:200:flags=bicubic,format=yuv420p" \
  -f lavfi -i "color=0x304a70:s=30x53:r=30:d=4,noise=c0s=70:c0f=0,scale=720:1280:flags=bicubic,format=yuv420p" -i "$2" \
  -filter_complex "[0][1]overlay=x='285+210*sin(t*1.1)':y='480+130*sin(t*0.7)':eval=frame,setsar=1[a];[2]setsar=1[b];[a][b]concat=n=2:v=1,format=yuv420p[v]" \
  -map "[v]" -map 3:a -t 22 -c:v libx264 -c:a aac "$1"
