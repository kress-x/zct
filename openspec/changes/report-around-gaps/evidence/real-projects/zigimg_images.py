import struct,subprocess,re
def pcx(xmin,ymin,xmax,ymax): 
    return bytes([10,5,1,8])+struct.pack('<4H',xmin,ymin,xmax,ymax)+struct.pack('<2H',72,72)+bytes(48)+bytes([0,3])+struct.pack('<2H',2,1)+bytes(58)+bytes(64)
def bmp(w,h):
    v4=struct.pack('<IiiHHIIIIII',108,w,h,1,24,0,0,2835,2835,0,0)+bytes(108-40)
    return b'BM'+struct.pack('<IHHI',122+16,0,0,122)+v4+bytes(64)
def tga(first,n,depth=24):
    return bytes([0,1,1])+struct.pack('<HHB',first,n,depth)+struct.pack('<HHHHBB',0,0,1,1,8,0x20)+bytes(3*n)+b'\0'+bytes(40)
gifh=b'GIF89a'+struct.pack('<HHBBB',1,1,0x80,0,0)+bytes([0,0,0,255,255,255])
img=b'\x2c'+struct.pack('<4HB',0,0,1,1,0)+b'\x02\x02\x44\x01\x00'
net=lambda d:b'\x21\xff\x0bNETSCAPE2.0'+d
C={'pcx ok':pcx(0,0,1,1),'pcx xmin>xmax':pcx(5,0,1,1),'pcx full':pcx(0,0,65535,0),
'ppm ok':b'P3\n1 1\n255\n1 2 3\n','ppm max 0':b'P3\n1 1\n0\n1 2 3\n','ppm bin max 0':b'P6\n1 1\n0\n\1\2\3','pgm bin max 0':b'P5\n1 1\n0\n\1',
'bmp ok':bmp(2,2),'bmp top-down':bmp(2,-2),'bmp neg width':bmp(-2,-2),
'tga ok':tga(0,4),'tga first entry 2':tga(2,4),'tga sum':tga(65535,4),
'gif ok':gifh+net(b'\x03\x01\0\0\0')+img+b'\x3b','gif empty loop':gifh+net(b'\0')+img+b'\x3b',
'gif text 255':gifh+b'\x21\x01\x0c'+bytes(12)+b'\xff'+bytes(256)+img+b'\x3b'}
for k,v in C.items():
    open('case.bin','wb').write(v)
    p=subprocess.run("mise exec -- zig test --dep zigimg -Mroot=h.zig --dep enabled_formats --dep zigimg -Mzigimg=../oss/zigimg/zigimg.zig -Menabled_formats=ef.zig",shell=True,capture_output=True,text=True)
    o=p.stdout+p.stderr
    m=re.findall(r'RESULT.*|panic: .*|error:.*',o)[:1]; w=re.findall(r'zigimg/(src/\S+?:\d+):\d+: 0x',o)[:1]
    print(f'{k:20}',m,w,flush=True)
