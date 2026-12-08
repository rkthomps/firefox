function getX(o) {
  return o.x;
}
let o = { x: 1, y: 2 };
let n = 0;
for (let i = 0; i < 100; i++) {
  n += getX(o);
}
print(n);
