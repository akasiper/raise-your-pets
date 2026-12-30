//! Vector3 and CFrame built the way Roblox builds them, for measuring time (`run.py --native-types`):
//! Vector3 is Luau's own vector value, CFrame a userdata with methods in native code. The tables in
//! tests/lens/roblox.luau do the same arithmetic but cost many times more, which says nothing about
//! the game. This is still not Roblox: it only takes the known overhead of the tables away.

use std::ffi::{c_char, c_int, CStr};

use mlua::ffi;
use mlua::{lua_State, Lua, Result};

const TAG: c_int = 77;

type V = [f64; 3];

/// Position and the right, up and back axes, f32 like the engine's.
#[repr(C)]
#[derive(Clone, Copy)]
struct Frame {
    p: [f32; 3],
    r: [[f32; 3]; 3],
}

const ONE: [[f32; 3]; 3] = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]];

fn wide(a: [f32; 3]) -> V {
    [a[0] as f64, a[1] as f64, a[2] as f64]
}

fn thin(a: V) -> [f32; 3] {
    [a[0] as f32, a[1] as f32, a[2] as f32]
}

fn dot(a: V, b: V) -> f64 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

fn cross(a: V, b: V) -> V {
    [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]
}

impl Frame {
    fn turn(&self, v: V) -> V {
        let (x, y, z) = (wide(self.r[0]), wide(self.r[1]), wide(self.r[2]));
        [0, 1, 2].map(|i| x[i] * v[0] + y[i] * v[1] + z[i] * v[2])
    }

    fn point(&self, v: V) -> [f32; 3] {
        let (t, p) = (self.turn(v), wide(self.p));
        thin([t[0] + p[0], t[1] + p[1], t[2] + p[2]])
    }

    fn times(&self, o: &Frame) -> Frame {
        Frame { p: self.point(wide(o.p)), r: o.r.map(|a| thin(self.turn(wide(a)))) }
    }

    fn inverse(&self) -> Frame {
        let r = [0, 1, 2].map(|i| [self.r[0][i], self.r[1][i], self.r[2][i]]);
        let t = Frame { p: [0.0; 3], r }.turn(wide(self.p));
        Frame { p: thin([-t[0], -t[1], -t[2]]), r }
    }

    fn around(a: V, t: f64) -> Frame {
        let (s, c) = t.sin_cos();
        let k = 1.0 - c;
        let [x, y, z] = a;
        Frame {
            p: [0.0; 3],
            r: [
                thin([c + x * x * k, y * x * k + z * s, z * x * k - y * s]),
                thin([x * y * k - z * s, c + y * y * k, z * y * k + x * s]),
                thin([x * z * k + y * s, y * z * k - x * s, c + z * z * k]),
            ],
        }
    }

    fn axis_angle(&self) -> (V, f64) {
        let (x, y, z) = (wide(self.r[0]), wide(self.r[1]), wide(self.r[2]));
        let a = [y[2] - z[1], z[0] - x[2], x[1] - y[0]];
        let m = dot(a, a).sqrt();
        let t = m.atan2(x[0] + y[1] + z[2] - 1.0);
        if m < 1e-9 {
            ([1.0, 0.0, 0.0], t)
        } else {
            (a.map(|v| v / m), t)
        }
    }

    fn lerp(&self, o: &Frame, f: f64) -> Frame {
        let (a, b) = (Frame { p: [0.0; 3], r: self.r }, Frame { p: [0.0; 3], r: o.r });
        let (axis, angle) = a.inverse().times(&b).axis_angle();
        let (p, q) = (wide(self.p), wide(o.p));
        Frame {
            p: thin([0, 1, 2].map(|i| p[i] + (q[i] - p[i]) * f)),
            r: a.times(&Frame::around(axis, angle * f)).r,
        }
    }
}

unsafe fn push(l: *mut lua_State, f: Frame) -> c_int {
    let p = ffi::lua_newuserdatataggedwithmetatable(l, size_of::<Frame>(), TAG) as *mut Frame;
    p.write(f);
    1
}

unsafe fn push_v(l: *mut lua_State, v: [f32; 3]) -> c_int {
    ffi::lua_pushvector(l, v[0], v[1], v[2]);
    1
}

unsafe fn frame(l: *mut lua_State, i: c_int) -> Frame {
    let p = ffi::lua_touserdatatagged(l, i, TAG) as *const Frame;
    if p.is_null() {
        ffi::luaL_error(l, c"CFrame expected".as_ptr());
    }
    *p
}

unsafe fn vector(l: *mut lua_State, i: c_int) -> V {
    let p = ffi::luaL_checkvector(l, i);
    [*p as f64, *p.add(1) as f64, *p.add(2) as f64]
}

unsafe fn num(l: *mut lua_State, i: c_int) -> f64 {
    ffi::luaL_checknumber(l, i)
}

unsafe fn name<'a>(p: *const c_char) -> &'a [u8] {
    CStr::from_ptr(p).to_bytes()
}

unsafe extern "C-unwind" fn v_new(l: *mut lua_State) -> c_int {
    let n = |i| ffi::luaL_optnumber(l, i, 0.0) as f32;
    push_v(l, [n(1), n(2), n(3)])
}

unsafe extern "C-unwind" fn v_index(l: *mut lua_State) -> c_int {
    let v = vector(l, 1);
    let m = dot(v, v).sqrt();
    match name(ffi::luaL_checkstring(l, 2)) {
        b"Magnitude" => {
            ffi::lua_pushnumber(l, m);
            1
        }
        b"Unit" => push_v(l, thin(v.map(|x| x / m))),
        _ => ffi::luaL_error(l, c"no such Vector3 member".as_ptr()),
    }
}

unsafe extern "C-unwind" fn v_call(l: *mut lua_State) -> c_int {
    let (a, b) = (vector(l, 1), vector(l, 2));
    match name(ffi::lua_namecallatom(l, std::ptr::null_mut())) {
        b"Dot" => {
            ffi::lua_pushnumber(l, dot(a, b));
            1
        }
        b"Cross" => push_v(l, thin(cross(a, b))),
        b"Lerp" => {
            let t = num(l, 3);
            push_v(l, thin([0, 1, 2].map(|i| a[i] + (b[i] - a[i]) * t)))
        }
        _ => ffi::luaL_error(l, c"no such Vector3 method".as_ptr()),
    }
}

unsafe extern "C-unwind" fn c_new(l: *mut lua_State) -> c_int {
    let n = ffi::lua_gettop(l);
    if n == 0 {
        return push(l, Frame { p: [0.0; 3], r: ONE });
    }
    if n < 3 {
        return push(l, Frame { p: thin(vector(l, 1)), r: ONE });
    }
    let p = thin([num(l, 1), num(l, 2), num(l, 3)]);
    if n < 7 {
        return push(l, Frame { p, r: ONE });
    }
    let (x, y, z, w) = (num(l, 4), num(l, 5), num(l, 6), num(l, 7));
    let r = [
        thin([1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y + z * w), 2.0 * (x * z - y * w)]),
        thin([2.0 * (x * y - z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z + x * w)]),
        thin([2.0 * (x * z + y * w), 2.0 * (y * z - x * w), 1.0 - 2.0 * (x * x + y * y)]),
    ];
    push(l, Frame { p, r })
}

unsafe extern "C-unwind" fn c_matrix(l: *mut lua_State) -> c_int {
    let (p, x, y) = (vector(l, 1), vector(l, 2), vector(l, 3));
    let z = if ffi::lua_gettop(l) > 3 { vector(l, 4) } else { cross(x, y) };
    push(l, Frame { p: thin(p), r: [thin(x), thin(y), thin(z)] })
}

unsafe extern "C-unwind" fn c_axis(l: *mut lua_State) -> c_int {
    let a = vector(l, 1);
    let m = dot(a, a).sqrt();
    push(l, Frame::around(a.map(|v| v / m), num(l, 2)))
}

unsafe extern "C-unwind" fn c_angles(l: *mut lua_State) -> c_int {
    let x = Frame::around([1.0, 0.0, 0.0], num(l, 1));
    let y = Frame::around([0.0, 1.0, 0.0], num(l, 2));
    let z = Frame::around([0.0, 0.0, 1.0], num(l, 3));
    push(l, x.times(&y).times(&z))
}

unsafe extern "C-unwind" fn c_index(l: *mut lua_State) -> c_int {
    let f = frame(l, 1);
    let v = match name(ffi::luaL_checkstring(l, 2)) {
        b"Position" => f.p,
        b"RightVector" | b"XVector" => f.r[0],
        b"UpVector" | b"YVector" => f.r[1],
        b"ZVector" => f.r[2],
        b"LookVector" => f.r[2].map(|v| -v),
        b"Rotation" => return push(l, Frame { p: [0.0; 3], r: f.r }),
        _ => ffi::luaL_error(l, c"no such CFrame member".as_ptr()),
    };
    push_v(l, v)
}

unsafe extern "C-unwind" fn c_call(l: *mut lua_State) -> c_int {
    let f = frame(l, 1);
    match name(ffi::lua_namecallatom(l, std::ptr::null_mut())) {
        b"Lerp" => push(l, f.lerp(&frame(l, 2), num(l, 3))),
        b"Inverse" => push(l, f.inverse()),
        b"PointToWorldSpace" => push_v(l, f.point(vector(l, 2))),
        b"VectorToWorldSpace" => push_v(l, thin(f.turn(vector(l, 2)))),
        b"ToAxisAngle" => {
            let (a, t) = f.axis_angle();
            push_v(l, thin(a));
            ffi::lua_pushnumber(l, t);
            2
        }
        _ => ffi::luaL_error(l, c"no such CFrame method".as_ptr()),
    }
}

unsafe extern "C-unwind" fn c_mul(l: *mut lua_State) -> c_int {
    let f = frame(l, 1);
    if ffi::lua_type(l, 2) == ffi::LUA_TVECTOR {
        return push_v(l, f.point(vector(l, 2)));
    }
    push(l, f.times(&frame(l, 2)))
}

unsafe fn shifted(l: *mut lua_State, sign: f32) -> c_int {
    let (mut f, v) = (frame(l, 1), thin(vector(l, 2)));
    for i in 0..3 {
        f.p[i] += v[i] * sign;
    }
    push(l, f)
}

unsafe extern "C-unwind" fn c_add(l: *mut lua_State) -> c_int {
    shifted(l, 1.0)
}

unsafe extern "C-unwind" fn c_sub(l: *mut lua_State) -> c_int {
    shifted(l, -1.0)
}

unsafe extern "C-unwind" fn c_eq(l: *mut lua_State) -> c_int {
    let (a, b) = (frame(l, 1), frame(l, 2));
    ffi::lua_pushboolean(l, (a.p == b.p && a.r == b.r) as c_int);
    1
}

type Member = (&'static CStr, ffi::lua_CFunction);

unsafe fn table(l: *mut lua_State, members: &[Member]) {
    ffi::lua_createtable(l, 0, members.len() as c_int);
    for (name, f) in members {
        ffi::lua_pushcfunctiond(l, *f, name.as_ptr());
        ffi::lua_setfield(l, -2, name.as_ptr());
    }
}

/// Sets the globals `Vector3` and `CFrame`.
pub fn install(lua: &Lua) -> Result<()> {
    unsafe {
        lua.exec_raw::<()>((), |l| {
            ffi::lua_pushvector(l, 0.0, 0.0, 0.0);
            table(l, &[(c"__index", v_index), (c"__namecall", v_call)]);
            ffi::lua_setmetatable(l, -2);
            ffi::lua_pop(l, 1);
            table(l, &[(c"new", v_new)]);
            for (name, v) in [
                (c"zero", [0.0; 3]),
                (c"one", [1.0; 3]),
                (c"xAxis", ONE[0]),
                (c"yAxis", ONE[1]),
                (c"zAxis", ONE[2]),
            ] {
                push_v(l, v);
                ffi::lua_setfield(l, -2, name.as_ptr());
            }
            ffi::lua_setglobal(l, c"Vector3".as_ptr());

            table(
                l,
                &[
                    (c"__index", c_index),
                    (c"__namecall", c_call),
                    (c"__mul", c_mul),
                    (c"__add", c_add),
                    (c"__sub", c_sub),
                    (c"__eq", c_eq),
                ],
            );
            ffi::lua_setuserdatametatable(l, TAG, -1);
            table(
                l,
                &[
                    (c"new", c_new),
                    (c"fromMatrix", c_matrix),
                    (c"fromAxisAngle", c_axis),
                    (c"Angles", c_angles),
                ],
            );
            push(l, Frame { p: [0.0; 3], r: ONE });
            ffi::lua_setfield(l, -2, c"identity".as_ptr());
            ffi::lua_setglobal(l, c"CFrame".as_ptr());
        })
    }
}
