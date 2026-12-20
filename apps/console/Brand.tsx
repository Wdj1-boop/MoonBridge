import { memo } from "react";

export function Brand() {
  return (
    <div className="brand">
      <svg viewBox="0 0 40 40" aria-hidden="true">
        <rect width="40" height="40" rx="12" fill="#48dfb2" />
        <path
          fill="#07262b"
          d="M5 27V16l8-6 7 9 7-9 8 6v11h-4V17l-4-2-7 10-7-10-4 2v10z"
        />
        <path
          d="M5 30h30"
          stroke="#07262b"
          strokeWidth="2.5"
          strokeLinecap="round"
        />
      </svg>
      MoonBridge<span>Native</span>
    </div>
  );
}

// Deterministic, scalable illustration. The fine cables and reflections stay crisp at any DPI.
const series = (length: number, draw: (i: number) => React.ReactNode) =>
  Array.from({ length }, (_, i) => draw(i));
const noise = (n: number) => Math.abs(Math.sin(n * 37.91 + 1.24) * 31942) % 1;
function Tower({ x, y, s }: { x: number; y: number; s: number }) {
  return (
    <g transform={`translate(${x} ${y}) scale(${s})`} strokeLinejoin="round">
      <path
        d="M-25 286L-20 3L-14 7L-12 286M12 286L14 0L21 3L26 286"
        fill="#0b2938"
        stroke="#4ea6a7"
        strokeWidth="1.4"
      />
      {[19, 87, 151, 203, 248].map((n) => (
        <path
          key={n}
          d={`M-15 ${n}l31 -4v7l-31 4z`}
          stroke="#3d8993"
          fill="#194e5d"
        />
      ))}
      <path
        d="M-24 283L-20 3M15 0L13 285M20 3L26 285"
        stroke="#85ffdc"
        fill="none"
        strokeWidth="1.6"
      />
      <path d="M-30 287v-12h62v12" fill="#123b47" stroke="#4b8b90" />
      {[-19, 17].map((a, i) => (
        <g key={a} transform={`translate(${a} ${i ? 0 : 4})`}>
          <path d="M0 2V-13" stroke="#89dbcd" />
          <circle cy="-13" r="8" fill="url(#beacon)" />
          <circle cy="-13" r="1.7" fill="white" />
        </g>
      ))}
    </g>
  );
}
export const Bridge = memo(function Bridge() {
  const cable = "M-30 307 Q57 306 223 105 Q414 363 597 207 Q697 284 870 284";
  const deck = "M-30 350 Q257 305 600 294 L870 288";
  const suspension = (
    a: number,
    b: number,
    c: number,
    d: number,
    e: number,
    f: number,
    n: number,
  ) =>
    series(n, (i) => {
      const t = (i + 1) / (n + 1),
        u = 1 - t,
        x = u * u * a + 2 * u * t * c + t * t * e,
        y = u * u * b + 2 * u * t * d + t * t * f;
      return (
        <line
          key={i}
          x1={x}
          x2={x}
          y1={y}
          y2={291 + 0.00009 * (x - 756) ** 2}
        />
      );
    });
  return (
    <svg
      className="bridge"
      viewBox="0 0 870 480"
      aria-hidden="true"
      preserveAspectRatio="xMidYMid meet"
    >
      <defs>
        <radialGradient id="sky">
          <stop stopColor="#26bda8" stopOpacity=".36" />
          <stop offset="1" stopColor="#0a2638" stopOpacity="0" />
        </radialGradient>
        <radialGradient id="beacon">
          <stop stopColor="#bbfff4" />
          <stop offset=".24" stopColor="#51ffd9" stopOpacity=".6" />
          <stop offset="1" stopColor="#38ffca" stopOpacity="0" />
        </radialGradient>
        <linearGradient id="moon" x2=".3" y2="1">
          <stop stopColor="#d4fff2" />
          <stop offset="1" stopColor="#52f0d2" stopOpacity=".15" />
        </linearGradient>
        <linearGradient id="lights">
          <stop stopColor="#55aaff" />
          <stop offset=".34" stopColor="#70ffdc" />
          <stop offset=".74" stopColor="#54d9db" />
          <stop offset="1" stopColor="#4584b9" />
        </linearGradient>
        <linearGradient id="depth" x2="0" y2="1">
          <stop stopColor="#18525a" />
          <stop offset="1" stopColor="#0a192c" />
        </linearGradient>
        <filter id="glow" x="-20%" y="-80%" width="140%" height="260%">
          <feGaussianBlur stdDeviation="4" />
        </filter>
      </defs>
      <ellipse cx="461" cy="272" rx="505" ry="244" fill="url(#sky)" />
      {series(86, (i) => (
        <circle
          key={i}
          cx={noise(i) * 840}
          cy={noise(i + 48) * 280}
          r={0.3 + noise(i + 10) * 0.9}
          opacity={noise(i + 15) * 0.6}
          fill="#bfffee"
        />
      ))}
      <g transform="translate(475 149)">
        <circle r="152" fill="url(#sky)" />
        <circle r="57" fill="url(#moon)" />
        <circle r="68" stroke="#9effdf" strokeOpacity=".26" fill="none" />
        <circle
          r="87"
          stroke="#75f7dd"
          strokeOpacity=".37"
          strokeDasharray="1 7"
          fill="none"
        />
        <path
          d="M-126 0h22M104 0h22M0 -126v22"
          stroke="#78d8ca"
          strokeOpacity=".4"
        />
      </g>
      {series(2, (j) => (
        <g key={j} opacity={0.5 + j * 0.3}>
          {series(74, (i) => {
            const x = i * 12 + j * 6,
              h =
                12 + noise(i + j * 71) * 70 + ((i + j * 6) % 17 === 0 ? 36 : 0),
              y = 340 - h + j * 24;
            return (
              <g key={i} transform={`translate(${x} ${y})`}>
                <rect
                  width={10 + noise(i + 1) * 8}
                  height={h - j * 24 > 0 ? h - j * 24 : 0}
                  fill={j ? "#0b2335" : "url(#depth)"}
                />
                {series(Math.max(0, Math.floor((h - j * 24) / 6)), (k) => (
                  <path
                    key={k}
                    d={`M2 ${k * 6 + 4}h2m3 0h2`}
                    stroke={i % 5 ? "#5eafb4" : "#9bc5ff"}
                    strokeOpacity={noise(i * 3 + k) * 0.5}
                  />
                ))}
              </g>
            );
          })}
        </g>
      ))}
      <path d="M0 340H870" stroke="#5acfce" opacity=".4" />
      {series(440, (i) => {
        const x = noise(i) * 860,
          y = 341 + noise(i + 27) ** 2 * 121;
        const glow = Math.max(
          ...[220, 475, 606].map((a) => Math.max(0, 1 - Math.abs(a - x) / 55)),
        );
        return (
          <path
            key={i}
            d={`M${x} ${y}h${noise(i + 82) * 48 + 1}`}
            opacity={
              (1 - (y - 340) / 125) *
              (0.08 + noise(i + 58) * (0.18 + glow * 0.56))
            }
            stroke={i % 3 ? "#58e5c7" : "#7bb3f1"}
            strokeWidth={0.5 + noise(i) * 1.4}
          />
        );
      })}
      <g stroke="#6cecd2" fill="none">
        <path d={cable} strokeWidth="4" opacity=".7" filter="url(#glow)" />
        <path d={cable} strokeWidth="1.3" />
        <path
          d="M-30 318Q106 282 259 101Q443 352 619 204Q723 279 870 286"
          strokeWidth="1.6"
        />
        <g strokeOpacity=".55" strokeWidth=".85">
          {suspension(-30, 307, 57, 306, 223, 105, 17)}
          {suspension(223, 105, 414, 363, 597, 207, 37)}
          {suspension(597, 207, 697, 284, 870, 284, 27)}
        </g>
      </g>
      <Tower x={241} y={101} s={1} />
      <Tower x={608} y={204} s={0.5} />
      <g fill="none" stroke="url(#lights)">
        <path d={deck} stroke="#071829" strokeWidth="13" />
        <path d={deck} strokeWidth="9" filter="url(#glow)" />
        <path d={deck} strokeWidth="2.4" />
        <path
          d={deck}
          transform="translate(0 -4)"
          strokeDasharray="2 5"
          stroke="white"
          strokeWidth="1.4"
        />
        <path d={deck} transform="translate(0 6)" strokeWidth="1.2" />
      </g>
      {[
        [111, 327],
        [260, 309],
        [400, 302],
        [573, 289],
        [671, 287],
      ].map(([x, y]) => (
        <circle key={x} cx={x} cy={y} r="14" fill="url(#beacon)" />
      ))}
    </svg>
  );
});
