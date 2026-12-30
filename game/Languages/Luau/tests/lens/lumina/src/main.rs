//! `lens-lumina-host <script>`: runs a Luau test with a `LUMINA` table that answers stream frames
//! the way the Lumina host does, on a clock the test controls:
//!   frame(base64, now_ms) -> base64     one POST /api/lumina/stream/tick
//!   player(user) -> table?              the authoritative state, to compare with
//!   shove(user, x, y, z)                moves a player: a wrong guess on purpose
//!   stats() -> table                    what the tick server counted
//!   terraforms() -> n                  brush strokes answered so far
//!   http(path, body?) -> status, body   Lumina's real routes, on the real clock (GET without a body)
//!   now(), sleep(seconds)               real time
//!   memory() -> bytes                   Luau memory after a full collection
//!   compile(text, name, native) -> fn   one module by itself, as native code if asked for
//!   schema                              the wire layout's hash

mod types;

use std::sync::{Arc, Mutex};

use axum::{body::to_bytes, body::Body, http::Request, Extension, Router};
use lumina_engine::host::terrain_stream::{self, WireVersion};
use lumina_engine::host::{sim_routes, stream_routes};
use lumina_engine::planet::{stream as terrain, Edits, PlanetSettings, PlanetTerrain};
use lumina_engine::sim::gate::GateConfig;
use lumina_engine::sim::planet_world::{PropSet, SimSettings};
use lumina_engine::sim::protocol::{base64_decode, base64_encode};
use lumina_engine::sim::tick::{Batch, NoSink, TickServer};
use lumina_engine::sim::vec3::V3;
use lumina_engine::wire::{frame, put_message, schema};
use mlua::chunk::Compiler;
use mlua::{Lua, Result, Table, Value, Variadic};
use tower::ServiceExt;

struct Host {
    run: tokio::runtime::Runtime,
    api: Router,
    planet: PlanetSettings,
    field: Arc<PlanetTerrain>,
    server: TickServer,
    terraforms: u32,
}

fn sim_settings(p: &PlanetSettings) -> SimSettings {
    let p = p.clamped();
    SimSettings { planet_radius: p.planet_radius, block_size: p.block_size, ..Default::default() }
}

impl Host {
    fn new() -> Self {
        let planet = PlanetSettings::default().clamped();
        let field = Arc::new(PlanetTerrain::new(&planet, Default::default()));
        Host {
            run: tokio::runtime::Runtime::new().expect("runtime"),
            api: terrain_stream::router(),
            server: TickServer::new(field.clone(), sim_settings(&planet), GateConfig::default(), Box::new(NoSink)),
            planet,
            field,
            terraforms: 0,
        }
    }

    fn call(&self, path: &str, body: &[u8]) -> (u16, bool, Vec<u8>) {
        let json = body.first() == Some(&b'{');
        let kind = if json { "application/json" } else { "application/octet-stream" };
        let mut req = Request::post(path).header("content-type", kind).body(Body::from(body.to_vec())).expect("request");
        req.extensions_mut().insert(Extension(WireVersion(2)).0);
        self.run.block_on(async {
            let res = self.api.clone().oneshot(req).await.expect("route");
            let text = res.headers().get("content-type").is_some_and(|v| v.as_bytes().starts_with(b"application/json"));
            (res.status().as_u16(), text, to_bytes(res.into_body(), 4 << 20).await.expect("body").to_vec())
        })
    }

    /// The simulation stands on the ground the planet routes serve.
    fn follow(&mut self, path: &str, body: &[u8]) {
        let settings = path.ends_with("/settings");
        if !settings && !path.ends_with("/terraform") {
            return;
        }
        let req: serde_json::Value = serde_json::from_slice(body).expect("json");
        let planet: PlanetSettings = serde_json::from_value(req["settings"].clone()).unwrap_or_default();
        let planet = planet.clamped();
        let moved = planet.field() != self.planet.field();
        if settings && !moved {
            return;
        }
        self.terraforms += u32::from(!settings);
        let export = self.call("/api/lumina/lens/planet/edits/export", body).2;
        let edits = terrain::decode_batch(&export).ok().and_then(|(_, r)| terrain::decode_edits(r[0]).ok()).map_or(Edits::new(), |e| e.1);
        self.planet = planet;
        self.field = Arc::new(PlanetTerrain::new(&self.planet, Arc::new(edits)));
        self.server.set_world(self.field.clone(), sim_settings(&self.planet), moved);
    }

    fn exchange(&mut self, raw: &[u8], now_ms: u64) -> std::result::Result<Vec<u8>, String> {
        let req = frame::FrameView::decode(raw).map_err(|e| e.to_string())?;
        let mut out = Vec::new();
        frame::begin(&mut out, req.seq);
        let mut count = 0;
        for m in req.messages() {
            match m[0] {
                0x70 => {
                    let (field, radius) = (self.field.clone(), self.planet.planet_radius);
                    let vis = |p: lumina_engine::geometry::vec::V3, l: lumina_engine::geometry::vec::V3| {
                        field.sun_visibility([p.x, p.y, p.z], [l.x, l.y, l.z], radius, 14)
                    };
                    let batch = Batch { now_ms, props: PropSet::ALL, vis: Some(&vis) };
                    match self.server.handle(m, &batch, &mut out) {
                        Ok(n) => count += n,
                        Err(e) => {
                            put_message(&mut out, |o| frame::put_error(o, 0x70, &e.to_string()));
                            count += 1;
                        }
                    }
                }
                0x08 => {
                    let sub = frame::SubRequest::decode(m).map_err(|e| e.to_string())?;
                    let (status, text, body) = self.call(sub.path, sub.body);
                    self.follow(sub.path, sub.body);
                    put_message(&mut out, |o| frame::SubResponse { req_id: sub.req_id, status, text, body: &body }.put(o));
                    count += 1;
                }
                id => {
                    put_message(&mut out, |o| frame::put_error(o, id, "not a tick request message"));
                    count += 1;
                }
            }
        }
        frame::finish(&mut out, 0, count);
        if req.flags & 4 != 0 {
            frame::compress(&mut out);
        }
        Ok(out)
    }
}

fn main() {
    let path = std::env::args().nth(1).expect("script");
    let lua = Lua::new();
    let has = |flag: &str| std::env::args().any(|a| a == flag);
    let mut compiler = Compiler::new().set_optimization_level(2).set_debug_level(1);
    if has("--native-types") {
        compiler = compiler.set_vector_ctor("Vector3.new").set_vector_type("Vector3");
        types::install(&lua).expect("types");
    }
    lua.set_compiler(compiler);
    lua.enable_jit(has("--codegen"));
    if let Err(e) = run(&lua, &path, has("--codegen")) {
        eprintln!("{e}");
        std::process::exit(1);
    }
}

fn run(lua: &Lua, path: &str, codegen: bool) -> Result<()> {
    let host = Arc::new(Mutex::new(Host::new()));
    let t: Table = lua.create_table()?;
    let h = host.clone();
    t.set("frame", lua.create_function(move |_, (body, now): (mlua::LuaString, f64)| {
        let raw = base64_decode(&body.to_string_lossy()).ok_or_else(|| mlua::Error::external("bad base64"))?;
        let reply = h.lock().unwrap().exchange(&raw, now as u64).map_err(mlua::Error::external)?;
        Ok(base64_encode(&reply))
    })?)?;
    let h = host.clone();
    t.set("player", lua.create_function(move |l, user: f64| {
        let h = h.lock().unwrap();
        let Some(s) = h.server.players.get(&(user as u64)) else { return Ok(None) };
        let (p, o) = (s.sim.player.pos, l.create_table()?);
        o.set("x", p.x)?;
        o.set("y", p.y)?;
        o.set("z", p.z)?;
        o.set("tick", s.tick as f64)?;
        o.set("epoch", s.gate.epoch)?;
        o.set("stalled", s.gate.stalled())?;
        o.set("grounded", s.sim.player.grounded)?;
        o.set("piloted", s.sim.ship.piloted)?;
        Ok(Some(o))
    })?)?;
    let h = host.clone();
    t.set("shove", lua.create_function(move |_, (user, x, y, z): (f64, f64, f64, f64)| {
        if let Some(s) = h.lock().unwrap().server.players.get_mut(&(user as u64)) {
            s.sim.player.pos = s.sim.player.pos + V3::new(x, y, z);
        }
        Ok(())
    })?)?;
    let h = host.clone();
    t.set("stats", lua.create_function(move |l, ()| {
        let s = h.lock().unwrap().server.stats;
        l.create_table_from([
            ("ticks", s.ticks), ("applied", s.applied), ("missed", s.missed), ("neutral", s.neutral), ("gaps", s.gaps),
            ("old", s.old), ("in_range", s.in_range), ("future", s.future), ("folded", s.folded), ("overflow", s.overflow),
            ("unsent", s.unsent), ("skipped", s.skipped), ("stalls", s.stalls), ("resumes", s.resumes),
        ])
    })?)?;
    let h = host.clone();
    t.set("terraforms", lua.create_function(move |_, ()| Ok(h.lock().unwrap().terraforms))?)?;
    // As `host::routes::router` puts them together, without the parts that need other services.
    let api: Router = sim_routes::router().merge(terrain_stream::router());
    let real: Router = api.clone().merge(stream_routes::router(api));
    let rt = tokio::runtime::Runtime::new()?;
    t.set("http", lua.create_function(move |l, (path, body): (String, Option<mlua::LuaString>)| {
        let req = match body {
            Some(b) => Request::post(path).header("content-type", "text/plain").body(Body::from(b.as_bytes().to_vec())),
            None => Request::get(path).body(Body::empty()),
        };
        let req = req.map_err(mlua::Error::external)?;
        let (status, body) = rt.block_on(async {
            let res = real.clone().oneshot(req).await.expect("route");
            (res.status().as_u16(), to_bytes(res.into_body(), 8 << 20).await.expect("body"))
        });
        Ok((status, l.create_string(&body)?))
    })?)?;
    let start = std::time::Instant::now();
    t.set("now", lua.create_function(move |_, ()| Ok(start.elapsed().as_secs_f64()))?)?;
    t.set("sleep", lua.create_function(|_, s: f64| {
        std::thread::sleep(std::time::Duration::from_secs_f64(s.max(0.0)));
        Ok(())
    })?)?;
    // Forgets every player and world, as a restarted Lumina would.
    let h = host.clone();
    t.set("restart", lua.create_function(move |_, ()| {
        *h.lock().unwrap() = Host::new();
        Ok(())
    })?)?;
    t.set("memory", lua.create_function(|l, ()| {
        l.gc_collect()?;
        l.gc_collect()?;
        Ok(l.used_memory())
    })?)?;
    t.set("compile", lua.create_function(move |l, (text, name, native): (mlua::LuaString, String, bool)| {
        l.enable_jit(codegen && native);
        let f = l.load(&*text.as_bytes()).set_name(format!("={name}")).into_function();
        l.enable_jit(codegen);
        f
    })?)?;
    t.set("schema", schema::hash())?;
    lua.globals().set("LUMINA", t)?;
    lua.globals().set("print", lua.create_function(|_, s: Variadic<Value>| {
        println!("{}", s.iter().map(|v| v.to_string()).collect::<Result<Vec<_>>>()?.join("\t"));
        Ok(())
    })?)?;
    // As Roblox runs scripts. Without it Luau looks every global up again and uses neither its
    // built-in math nor native code, which made everything here about four times slower.
    lua.sandbox(true)?;
    lua.load(std::fs::read(path)?).set_name("=test").exec()
}
