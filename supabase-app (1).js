/* ECO-TING : penghubung Supabase.
   Dimuat SETELAH script utama index.html. Fungsi yang tadinya memakai
   localStorage diganti agar memakai Supabase Auth + database. */
var SB_URL="https://vttnjribsgqdjnhcgcse.supabase.co";
var SB_KEY="sb_publishable_c2wM00IgRSCdiZAYljMgCg_RdbfEffd"; // kunci publik; keamanan dijaga RLS di database
var BALIK=location.origin+location.pathname; // alamat tujuan setelah klik tautan di email
var sb=supabase.createClient(SB_URL,SB_KEY),NM={};
function kosong(){return{users:[],orders:[],session:null,wd:[]}}
DB=kosong();

/* ---------- pengganti fungsi lama ---------- */
function save(){}
function uname(id){var u=DB.users.find(function(x){return x.id===id});return u?dn(u):(NM[id]||"-")}
function rt(p){return{v:p.rs||0,n:p.rn||0}}   // rating sudah dihitung server
async function api(fn,args){var r=await sb.rpc(fn,args);if(r.error){toast(r.error.message);return false}return true}
async function sesudah(f,t){closeSheet();await muat();render();if(f)f();toast(t)}
function pesan(m){return /invalid login/i.test(m)?"Email, kata sandi, atau peran tidak cocok":/not confirmed/i.test(m)?"Email belum dikonfirmasi. Cek kotak masuk emailmu":/already registered/i.test(m)?"Email sudah terdaftar":m}

/* ---------- ambil semua data milik pengguna dari Supabase ---------- */
async function muat(){
var s=(await sb.auth.getSession()).data.session;DB=kosong();
if(!s)return;
var p=await sb.rpc("profil_saya");
if(p.error||!p.data||!p.data.length){await sb.auth.signOut();return}
var r=p.data[0],u={id:r.id,nama:r.nama,usaha:r.usaha||"",email:s.user.email,role:r.role,saldo:+r.saldo,bank:r.bank,rek:r.rek,jarak:+r.jarak_km||0,rs:+r.rt||0,rn:r.rn||0};
if(u.role==="pengepul")u.harga=r.harga;
DB.session=u.id;DB.users=[u];
var q=[sb.rpc("daftar_order")];
if(u.role==="pengumpul")q.push(sb.rpc("daftar_pengepul"),sb.from("penarikan").select("bank,nominal,dibuat").order("id"));
var x=await Promise.all(q);
x.forEach(function(k){if(k.error)toast(k.error.message)});
(x[0].data||[]).forEach(function(o){NM[o.by_id]=o.byn;NM[o.to_id]=o.ton;
DB.orders.push({id:o.id,by:o.by_id,to:o.to_id,jenis:o.jenis,jid:o.jid,berat:+o.berat,hrg:o.hrg,est:+o.est,metode:o.metode,alamat:o.alamat,ongkir:o.ongkir,status:o.status,final:+o.final,total:+o.total,rate:o.rate,tgl:o.tgl})});
((x[1]&&x[1].data)||[]).forEach(function(g){DB.users.push({id:g.id,nama:g.usaha,usaha:g.usaha,role:"pengepul",harga:g.harga,jarak:+g.jarak_km||0,rs:+g.rt||0,rn:g.rn||0})});
((x[2]&&x[2].data)||[]).forEach(function(w){DB.wd.push({u:u.id,m:w.bank,n:+w.nominal,t:new Date(w.dibuat).toLocaleDateString("id-ID")})})}

/* ---------- auth ---------- */
async function doLogin(){
var e=document.getElementById("e").value.trim().toLowerCase(),p=document.getElementById("p").value;
var r=await sb.auth.signInWithPassword({email:e,password:p});
if(r.error){if(/not confirmed/i.test(r.error.message)){await sb.auth.resend({type:"signup",email:e,options:{emailRedirectTo:BALIK}});return toast("Email belum dikonfirmasi. Tautan konfirmasi dikirim ulang ke emailmu")}return toast(pesan(r.error.message))}
await muat();
if(!me()||me().role!==ROLE){await sb.auth.signOut();DB=kosong();toast("Email, kata sandi, atau peran tidak cocok");return render()}
T="home";render()}
async function doReg(){
var n=document.getElementById("n").value.trim(),e=document.getElementById("e").value.trim().toLowerCase(),p=document.getElementById("p").value;
var us=ROLE==="pengepul"?document.getElementById("us").value.trim():"";
if(!n||!e||p.length<6)return toast("Isi nama, email, dan sandi minimal 6 karakter");
if(ROLE==="pengepul"&&!us)return toast("Isi nama usaha / bank sampah");
var bk=document.getElementById("bk").value,rk=document.getElementById("rk").value.replace(/[\s-]/g,"");
if(!/^\d{8,16}$/.test(rk))return toast("Nomor rekening harus 8–16 angka");
var r=await sb.auth.signUp({email:e,password:p,options:{emailRedirectTo:BALIK,data:{nama:n,usaha:us,role:ROLE,bank:bk,rek:rk}}});
if(r.error)return toast(pesan(r.error.message));
if(r.data.user&&r.data.user.identities&&!r.data.user.identities.length)return toast("Email sudah terdaftar");
if(!r.data.session){AM="masuk";render();return toast("Akun dibuat. Cek emailmu untuk konfirmasi, lalu masuk")}
await muat();T="home";render();toast("Akun dibuat. Selamat datang, "+n)}
async function logout(){await sb.auth.signOut();DB=kosong();render()}

/* ---------- transaksi ---------- */
async function kirim(){
keep();var u=me(),it=items();
if(!it.length)return toast("Isi berat minimal satu jenis sampah");
if(FORM.m==="Dijemput"&&!(FORM.a||"").trim())return toast("Isi alamat penjemputan");
if(FORM.m==="Dijemput"&&u.saldo<ONGKIR)return toast("Saldo belum cukup untuk ongkir");
if(await api("ajukan_setoran",{p_pengepul:FORM.p,p_items:it.map(function(x){return{jenis_id:x.i,berat:x.b}}),p_metode:FORM.m,p_alamat:FORM.a||""}))
await sesudah(null,"Setoran diajukan ("+it.length+" jenis). Tunggu verifikasi pengepul")}
async function terima(id){
var v=parseFloat(document.getElementById("vb").value);
if(!(v>0))return toast("Isi berat hasil timbang");
if(await api("terima_setoran",{p_order:id,p_berat:v}))await sesudah(verifikasiUI,"Diterima. Saldo pengumpul diperbarui")}
async function tolak(id){if(await api("tolak_setoran",{p_order:id}))await sesudah(verifikasiUI,"Setoran ditolak")}
async function rate(id,n){if(await api("beri_rating",{p_order:id,p_bintang:n}))await sesudah(riwayat,"Terima kasih atas penilaianmu")}
async function tarik(){
var u=me(),n=parseInt(document.getElementById("wn").value),b=u.bank;
if(!u.rek)return toast("Nomor rekening belum diisi di akun");
if(!(n>=10000))return toast("Minimal penarikan Rp10.000");
if(n>u.saldo)return toast("Saldo tidak cukup");
if(await api("tarik_saldo",{p_nominal:n}))await sesudah(null,"Penarikan "+rp(n)+" ke "+b+" diproses")}
async function simpanKelola(){
var h=[],n=0;
for(var i=0;i<JENIS.length;i++){var on=document.getElementById("kc"+i).checked,v=parseInt(document.getElementById("kh"+i).value);
if(on&&!(v>0))return toast("Isi harga untuk "+JENIS[i][0]);h.push(on?v:0);if(on)n++}
if(await api("simpan_harga",{p_harga:h}))await sesudah(null,n?n+" jenis sampah aktif. Harga disimpan":"Semua jenis dinonaktifkan")}

/* ---------- tampilan: buang bagian khusus demo lokal ---------- */
var _render=render;
render=function(){_render();
var h=document.querySelector(".hint");
if(h)h.innerHTML="Belum punya akun? Pilih <b>Daftar</b>. Untuk mencoba alur lengkap, buat satu akun <b>Pengepul</b> dan satu akun <b>Pengumpul</b>.";
document.querySelectorAll(".btn.o").forEach(function(b){if(/Reset data demo/.test(b.textContent))b.remove()})};

/* ---------- mulai ---------- */
muat().then(function(){render()});
sb.auth.onAuthStateChange(function(ev){if(ev==="SIGNED_OUT"){DB=kosong();render()}});
document.addEventListener("visibilitychange",function(){if(!document.hidden&&DB.session&&!document.getElementById("sh"))muat().then(render)});
