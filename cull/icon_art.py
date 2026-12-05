# Generates the icon artwork (AppIcon.icon/Assets/*.svg and previews) for Fuji Cull. Needs Python 3 with shapely
# and Pillow:  python3 icon_art.py svg 2 AppIcon.icon/Assets   |   python3 icon_art.py sheet levels.png
# Level 2 is the one in use. The layers never overlap, so the order Icon Composer stacks them in does not matter.
import math, json, os, sys
from shapely.geometry import Polygon, Point, box, MultiPolygon
from shapely.ops import unary_union
from PIL import Image, ImageDraw, ImageFont
SS=4

def flank(x0,y0,x1,y1,n=40): return [(x0+(x1-x0)*i/n, y0+(y1-y0)*((i/n)**0.8)) for i in range(n+1)]
L=flank(400,300,-40,1100); R=flank(624,300,1064,1100)
def xat(fl,y):
    for (x0,y0),(x1,y1) in zip(fl,fl[1:]):
        if y0<=y<=y1: return x0+(x1-x0)*(y-y0)/(y1-y0)

def mountain(crater):
    top=[(624,300),(512,300)] if not crater else [(624,300),(596,291),(566,304),(538,293),(510,305),(482,292),(452,303),(424,294)]
    return Polygon(top+[(400,300)]+L[1:]+R[::-1][:-1])

def teeth(p0,p1,n,amp,drips=()):
    """Points from p0 to p1 with n downward teeth of height amp; drips: {index: extra length}."""
    out=[]; dx,dy=p1[0]-p0[0],p1[1]-p0[1]
    for i in range(n):
        a=(p0[0]+dx*i/n, p0[1]+dy*i/n); m=(p0[0]+dx*(i+.5)/n, p0[1]+dy*(i+.5)/n)
        out.append(a)
        extra=dict(drips).get(i,0)
        out.append((m[0], m[1]+amp+extra))
    return out

def snowline(level):
    A=(xat(L,462),462); N=(470,600); B=(xat(R,410),410)
    if level==1: return [A,N,B]
    drips={} if level<3 else None
    left=teeth(A,N,2,13,{0:34} if level==3 else {})
    right=teeth(N,B,4,13,{2:40} if level==3 else {})
    return left+right+[B]

def design(level):
    M=mountain(level>=2)
    line=snowline(level)
    # left end goes out past the left flank, right end past the right flank, then up
    above=Polygon([(-200,line[0][1])]+line+[(1300,line[-1][1]),(1300,-200),(-200,-200)])
    snow=M.intersection(above)
    body=M.difference(snow)
    layers=[]
    sky_fg=None
    if level>=2:
        sun=Point(712,330).buffer(128,resolution=64).difference(M)
        layers.append(('sun',sun,'#FFE6B8','#C9A9D9'))
    fg=None; cloud=None
    if level>=3:
        # a low cloud band across the flanks and a dark ridge in front
        c=[]
        for cx,cy,w,h in [(300,800,380,40),(860,760,300,36)]:
            c.append(box(cx-w/2+h/2,cy-h/2,cx+w/2-h/2,cy+h/2).union(Point(cx-w/2+h/2,cy).buffer(h/2,resolution=32)).union(Point(cx+w/2-h/2,cy).buffer(h/2,resolution=32)))
        cloud=unary_union(c).intersection(box(0,0,1024,1024))
        ridge=Polygon([(-50,1100),(-50,930)]+[(x, 930-60*math.sin(math.pi*(x+50)/700)**2 if x<650 else 925-40*math.sin(math.pi*(x-650)/500)**2) for x in range(-50,1101,25)]+[(1100,1100)])
        fg=ridge.intersection(box(-50,0,1100,1100))
        body=body.difference(fg).difference(cloud); snow=snow.difference(cloud)
        cloud=cloud.difference(fg)
    if level>=2:
        # two faces: lit from the left, the right side in shade, split along a ridge from the notch
        shade=Polygon([(468,566),(600,1200),(1300,1200),(1300,-200),(560,-200)])
        lit=body.difference(shade); dark=body.intersection(shade)
        layers+= [('mountain-lit',lit,'#3C4590','#5A63A8'),('mountain-shade',dark,'#272C58','#3F4680')]
    else:
        layers.append(('mountain',body,'#2E3460','#4A507F'))
    layers.append(('snow',snow,'#FFFFFF','#F2F2F7'))
    if cloud is not None: layers.append(('cloud',cloud,'#FFF4EA','#8E8AAE'))
    if fg is not None: layers.append(('ridge',fg,'#1B1F3E','#0F1124'))
    return layers

SKY=[(0,(1.0,.80,.52)),(.62,(.98,.52,.33)),(1,(.86,.30,.27))]
SKYD=[(0,(.20,.18,.30)),(1,(.07,.07,.11))]
def vgrad(S,stops):
    im=Image.new('RGBA',(1,S)); 
    for y in range(S):
        t=y/(S-1)
        for i in range(len(stops)-1):
            if stops[i][0]<=t<=stops[i+1][0]:
                u=(t-stops[i][0])/(stops[i+1][0]-stops[i][0]); c=[stops[i][1][j]+(stops[i+1][1][j]-stops[i][1][j])*u for j in range(3)]
        im.putpixel((0,y),tuple(int(v*255) for v in c)+(255,))
    return im.resize((S,S))
def polys(g):
    if g.is_empty: return []
    return list(g.geoms) if hasattr(g,'geoms') else [g]
def render(level,px,dark=False):
    S=1024*SS; im=vgrad(S,SKYD if dark else SKY); d=ImageDraw.Draw(im)
    for name,g,cl,cd in design(level):
        for p in polys(g):
            if p.geom_type!='Polygon': continue
            d.polygon([(x*SS,y*SS) for x,y in p.exterior.coords],fill=cd if dark else cl)
            for hole in p.interiors:
                d.polygon([(x*SS,y*SS) for x,y in hole.coords],fill=None)
    tile=im.resize((824*SS,824*SS),Image.LANCZOS)
    m=Image.new('L',tile.size,0); ImageDraw.Draw(m).rounded_rectangle((0,0,tile.size[0]-1,tile.size[1]-1),185*SS,fill=255)
    out=Image.new('RGBA',(S,S),(0,0,0,0)); out.paste(tile,(100*SS,100*SS),m)
    return out.resize((px,px),Image.LANCZOS)

def svg(g,color):
    def ring(c): return "M"+" L".join(f"{x:.1f},{y:.1f}" for x,y in list(c)[:-1])+" Z"
    ds=" ".join(ring(p.exterior.coords)+" "+" ".join(ring(h.coords) for h in p.interiors) for p in polys(g) if p.geom_type=='Polygon')
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n  <path fill="{color}" fill-rule="evenodd" d="{ds}"/>\n</svg>\n'

if __name__=='__main__':
    if sys.argv[1]=='sheet':
        f=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',28)
        W=3*600+40; im=Image.new('RGBA',(W,1060),(236,236,240,255)); dd=ImageDraw.Draw(im)
        dd.rectangle((0,560,W,1060),fill=(30,30,34,255))
        for i,(lv,lab) in enumerate([(1,'1  As sent'),(2,'2  Faceted, jagged snowcap, sun'),(3,'3  Plus snow gullies, cloud, ridge')]):
            x=30+i*600
            im.alpha_composite(render(lv,470),(x,20)); dd.text((x+10,500),lab,fill=(40,40,40),font=f)
            im.alpha_composite(render(lv,300,True),(x,590))
            xx=x+320
            for p in (128,32,16):
                im.alpha_composite(render(lv,p),(xx,590)); im.alpha_composite(render(lv,p,True),(xx,740)); xx+=p+14
        im.convert('RGB').save(sys.argv[2])
    elif sys.argv[1]=='svg':
        lv=int(sys.argv[2]); out=sys.argv[3]; names=[]
        for name,g,cl,cd in design(lv):
            open(os.path.join(out,name+'.svg'),'w').write(svg(g,cl)); names.append((name,cl,cd))
        print(json.dumps(names))
