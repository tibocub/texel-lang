import std/os, std/strutils, std/math
type Body = object
  x, y, z, vx, vy, vz, mass: float
const
  PI = 3.141592653589793
  SOLAR_MASS = 4.0 * PI * PI
  DAYS = 365.24
var bs = [
  Body(mass: SOLAR_MASS),
  Body(x: 4.84143144246472090e+00, y: -1.16032004402742839e+00, z: -1.03622044471123109e-01, vx: 1.66007664274403694e-03 * DAYS, vy: 7.69901118419740425e-03 * DAYS, vz: -6.90460016972063023e-05 * DAYS, mass: 9.54791938424326609e-04 * SOLAR_MASS),
  Body(x: 8.34336671824457987e+00, y: 4.12479856412430479e+00, z: -4.03523417114321381e-01, vx: -2.76742510726862411e-03 * DAYS, vy: 4.99852801234917238e-03 * DAYS, vz: 2.30417297573763929e-05 * DAYS, mass: 2.85885980666130812e-04 * SOLAR_MASS),
  Body(x: 1.28943695621391310e+01, y: -1.51111514016986312e+01, z: -2.23307578892655734e-01, vx: 2.96460137564761618e-03 * DAYS, vy: 2.37847173959480950e-03 * DAYS, vz: -2.96589568540237556e-05 * DAYS, mass: 4.36624404335156298e-05 * SOLAR_MASS),
  Body(x: 1.53796971148509165e+01, y: -2.59193146099879641e+01, z: 1.79258772950371181e-01, vx: 2.68067772490389322e-03 * DAYS, vy: 1.62824170038242295e-03 * DAYS, vz: -9.51592254519715870e-05 * DAYS, mass: 5.15138902046611451e-05 * SOLAR_MASS)]
proc energy(): float =
  for i in 0 ..< 5:
    result += 0.5 * bs[i].mass * (bs[i].vx * bs[i].vx + bs[i].vy * bs[i].vy + bs[i].vz * bs[i].vz)
    for j in i + 1 ..< 5:
      let dx = bs[i].x - bs[j].x
      let dy = bs[i].y - bs[j].y
      let dz = bs[i].z - bs[j].z
      result -= bs[i].mass * bs[j].mass / sqrt(dx * dx + dy * dy + dz * dz)
proc advance(dt: float) =
  for i in 0 ..< 5:
    for j in i + 1 ..< 5:
      let dx = bs[i].x - bs[j].x
      let dy = bs[i].y - bs[j].y
      let dz = bs[i].z - bs[j].z
      let d2 = dx * dx + dy * dy + dz * dz
      let mag = dt / (d2 * sqrt(d2))
      bs[i].vx -= dx * bs[j].mass * mag
      bs[i].vy -= dy * bs[j].mass * mag
      bs[i].vz -= dz * bs[j].mass * mag
      bs[j].vx += dx * bs[i].mass * mag
      bs[j].vy += dy * bs[i].mass * mag
      bs[j].vz += dz * bs[i].mass * mag
  for i in 0 ..< 5:
    bs[i].x += dt * bs[i].vx
    bs[i].y += dt * bs[i].vy
    bs[i].z += dt * bs[i].vz
let n = if paramCount() >= 1: parseInt(paramStr(1)) else: 1000
var px, py, pz = 0.0
for b in bs:
  px += b.vx * b.mass
  py += b.vy * b.mass
  pz += b.vz * b.mass
bs[0].vx = -px / SOLAR_MASS
bs[0].vy = -py / SOLAR_MASS
bs[0].vz = -pz / SOLAR_MASS
echo formatFloat(energy(), ffDecimal, 9)
for i in 0 ..< n: advance(0.01)
echo formatFloat(energy(), ffDecimal, 9)
