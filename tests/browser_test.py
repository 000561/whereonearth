"""Offline UI smoke test. External libraries, imagery and backend are mocked."""
from pathlib import Path
from playwright.sync_api import sync_playwright
import json
root=Path(__file__).resolve().parents[1]
mock='''window.supabase={createClient(){let u=null,cb=()=>{},s=null;const players=[{uid:'u',name:'Tester',answered:false,total:0},{uid:'v',name:'Friend',answered:false,total:0}];return {auth:{getSession:async()=>({data:{session:null}}),onAuthStateChange(f){cb=f},signInAnonymously:async()=>{u={id:'u',is_anonymous:true};cb('SIGNED_IN',{user:u});return {data:{user:u}}}},channel(){return {on(){return this},subscribe(){return this}}},removeChannel(){},async rpc(name,a){if(name==='woe_create'){s={id:'room',code:'ABCDEF1234',host:'u',settings:a.p_settings,phase:'lobby',round:0,players,deadline:null};return {data:'room'}}if(name==='woe_state'){return {data:JSON.parse(JSON.stringify({...s,now:new Date().toISOString()}))}}if(name==='woe_start'){s.phase='playing';s.round=1;s.image={provider:'mapillary',id:'123'};s.deadline=new Date(Date.now()+120000).toISOString()}if(name==='woe_guess'){s.players[0].answered=true;s.deadline=new Date(Date.now()+15000).toISOString()}if(name==='woe_next'){s.phase='finished'}if(name==='woe_leave_lobby'){}return {data:null}},_result(){s.phase='result';s.image.lat=35;s.image.lng=139;s.results=[{uid:'u',name:'Tester',score:5000,distance:0,lat:35,lng:139},{uid:'v',name:'Friend',score:0,distance:null,lat:null,lng:null}];s.players[0].total=5000}}}};const old=window.supabase.createClient;window.supabase.createClient=(...a)=>window.mockClient=old(...a);'''
mapmock='''window.maplibregl={Map:class{constructor(){window.mockMap=this;this.handlers={};this.sources={}}addControl(){}on(n,f){this.handlers[n]=f}once(n,f){if(n==='load')f()}resize(){}jumpTo(){}flyTo(){}fitBounds(){}getLayer(){return false}getSource(n){return this.sources[n]}removeSource(n){delete this.sources[n]}removeLayer(){}addSource(n,s){this.sources[n]=s}addLayer(){}isStyleLoaded(){return true}},NavigationControl:class{},Marker:class{setLngLat(){return this}addTo(){return this}remove(){}},LngLatBounds:class{extend(){}}};'''
feature={'type':'Feature','properties':{'ADM0_A3':'JPN','CONTINENT':'Asia','NAME_JA':'日本'},'geometry':{'type':'Polygon','coordinates':[[[138,34],[140,34],[140,36],[138,36],[138,34]]]}}
def html(config, mocks=''):
    from bs4 import BeautifulSoup
    soup=BeautifulSoup((root/'index.html').read_text(),'html.parser')
    for tag in soup.select('script,link[rel=stylesheet]'):tag.decompose()
    css=soup.new_tag('style');css.string=(root/'style.css').read_text();soup.head.append(css)
    for content in [config,mocks,(root/'geo.js').read_text(),(root/'app.js').read_text()]:
        script=soup.new_tag('script');script.string=content;soup.body.append(script)
    return str(soup)
with sync_playwright() as p:
    b=p.chromium.launch(executable_path='/usr/bin/chromium',args=['--no-sandbox'])
    page=b.new_page(viewport={'width':393,'height':852});page.set_default_timeout(4000);errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
    page.set_content(html((root/'config.js').read_text()));page.wait_for_function("document.getElementById('notice').textContent.includes('Supabase')")
    assert page.locator('#home').is_visible();assert page.evaluate('document.documentElement.scrollWidth<=innerWidth')
    page.locator('#nickname').fill('Tester');page.locator('#guest').click();assert 'Supabase未設定' in page.locator('#notice').inner_text()
    assert not errors,errors
    page.close();page=b.new_page(viewport={'width':393,'height':852});page.set_default_timeout(4000);page.on('pageerror',lambda e:errors.append(str(e)))
    config="window.WOE_CONFIG={supabaseUrl:'https://example.invalid',supabasePublishableKey:'public-test',mapillaryClientToken:'MLY|test'};"
    mocks=mock+mapmock+"window.mapillary={Viewer:class{on(){}async moveTo(){}remove(){}}};window.fetch=async()=>({ok:true,json:async()=> ("+json.dumps({'features':[feature]})+")});"
    page.set_content(html(config,mocks));page.locator('#nickname').fill('Tester');page.locator('#guest').click();page.wait_for_function("document.getElementById('authStatus').textContent.includes('ゲスト')")
    page.locator('#createOpen').click();page.wait_for_function("document.getElementById('regionStatus').textContent.includes('出題範囲：')")
    assert page.locator('#rounds').input_value()=='5';assert page.locator('#seconds').input_value()=='120';assert page.locator('#grace').input_value()=='15';assert page.locator('#capacity').input_value()=='10'
    page.locator('#createRoom').click();page.wait_for_function("document.getElementById('roomCode').textContent==='ABCDEF1234'")
    page.evaluate("WOEGeo.prepare=async(r,n)=>Array.from({length:n},(_,i)=>({provider:'mapillary',id:String(i+1),lat:35,lng:139}))")
    page.locator('#start').click();page.wait_for_function("document.getElementById('roundLabel').textContent==='ROUND 1 / 5'")
    page.evaluate("mockMap.handlers.click({lngLat:{lat:35,lng:139}})");page.locator('#guess').click();page.wait_for_function("document.getElementById('guessHint').textContent.includes('回答済み')")
    assert page.locator('#guess').is_disabled();assert int(page.locator('#timer').inner_text().split(':')[1])<=15
    page.evaluate('mockClient._result()');page.wait_for_function("document.getElementById('timer').textContent==='RESULT'")
    assert '5,000' in page.locator('#roundResults').inner_text();page.locator('#nextRound').click();page.wait_for_function("!document.getElementById('finished').hidden")
    assert '5,000' in page.locator('#ranking').inner_text();assert not errors,errors
    print('PASS: offline mobile UI, defaults, guest, lobby, mock round, guess, shortened timer, result, final ranking')
    b.close()
