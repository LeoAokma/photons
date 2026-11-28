"""Analyze validated CFA grids produced by field.swift. Arguments: data directory, figure path."""
from pathlib import Path
import plistlib
import sys
import warnings

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from scipy.interpolate import RegularGridInterpolator
from scipy.optimize import minimize_scalar

base, figure = map(Path, sys.argv[1:])
lenses = {
    "APO-Digitar 43XL + iiic": ("43XL + IIIC", 43),
    "APO-Digitar 43XL + 2i": ("43XL + 2i", 43),
    "APO-Digitar 60XL + 2i": ("60XL + 2i", 60),
    "APO-Digitar 80N": ("80N", 80),
    "APO Sironar Digital 105/5.6": ("105 Sironar", 105),
    "APO-Digitar 120AA": ("120AA", 120),
    "APO-Digitar 120N": ("120N", 120),
}
axis = np.arange(-78, 78.01, 0.5)
X, Y = np.meshgrid(axis, axis)
R = np.hypot(X, Y)
points = np.stack([Y, X], axis=-1)

def sample(c):
    g = c["grid"]
    assert g["channels"] == ["R", "G1", "B", "G2"]
    data = np.frombuffer(g["values"], "<f4").astype(float).reshape(len(g["y"]), len(g["x"]), 4)
    if g["space"] == "camera-cfa-black-subtracted-v1":
        data -= 2
    else:
        assert g["space"] == "camera-cfa-normalized-v2"
    good = (data[:, :, 1] > 0) & (data[:, :, 3] > 0)
    green = np.full(good.shape, np.nan)
    green[good] = np.log2(data[:, :, 1][good] * data[:, :, 3][good]) / 2
    coords = np.array(g["y"]) + c["shiftY"], np.array(g["x"]) + c["shiftX"]
    return RegularGridInterpolator(coords, green, bounds_error=False, fill_value=np.nan)(points)

def ring(r):
    return (R >= r - 0.5) & (R < r + 0.5)

def theory(r, f):
    return 2 * np.log2(1 + (r / f)**2)

def rms(values):
    return np.sqrt(np.mean(values**2))

def nanmedian(values, axis=None):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        return np.nanmedian(values, axis=axis)

def model_fits(curve, f, train_end, test_end):
    radii = np.arange(1, test_end + 1)
    y = curve[radii]
    d = theory(radii, f)
    train = radii <= train_end
    a = np.dot(y[train], d[train]) / np.dot(d[train], d[train])
    s = minimize_scalar(lambda s: np.sum((theory(radii[train], s) - y[train])**2),
                        bounds=(5, 1000), method="bounded").x
    errors = np.stack([d - y, a*d - y, theory(radii, s) - y])
    return a, s, [rms(e[train]) for e in errors], [rms(e[~train]) for e in errors] if (~train).any() else []

fields, control, holdout = {}, {}, {}
for path in sorted(base.glob("*.plist")):
    p = plistlib.loads(path.read_bytes())
    label, f = lenses[p["name"]]
    caps = [c for c in p["captures"] if c["orientation"] == 1]
    stack = np.array([sample(c) for c in caps])
    # Check whether shot-to-shot changes in level explain the measured falloff.
    # Compare the same physical locations in overlapping, well-lit parts of the flats.
    A, b = [], []
    for i in range(len(caps)):
        for j in range(i):
            paired = (R <= 42) & np.isfinite(stack[i]) & np.isfinite(stack[j])
            if paired.sum() >= 40:
                row = np.zeros(len(caps)); row[i] = 1; row[j] = -1
                A.append(row); b.append(np.median((stack[i] - stack[j])[paired]))
    assert np.linalg.matrix_rank(A) == len(caps) - 1
    offsets = np.linalg.lstsq(A, b, rcond=None)[0]
    for result, data in [(fields, stack - offsets[:, None, None]), (control, stack)]:
        field = nanmedian(data, axis=0)
        result[label] = nanmedian(field[R < 2]) - field
    if label.startswith("43XL"):
        ci = next(i for i,c in enumerate(caps) if c["shiftX"] == 0 and c["shiftY"] == 0)
        gains = np.full(R.shape, np.nan)
        for x,y,gain in np.loadtxt(path.with_suffix(".csv"), delimiter=",", skiprows=1):
            gains[round((y-axis[0])*2), round((x-axis[0])*2)] = np.log2(gain)
        holdout[label] = (stack[ci], stack[ci] + gains)
    print(label, "overlap exposure range", np.ptp(offsets).round(3))

r = np.arange(0, 77)
curves = {}
for name, (label, f) in lenses.items():
    E = fields[label]
    curves[label] = curve = np.array([nanmedian(E[ring(k)]) for k in r])
    a, s, inside, outside = model_fits(curve, f, 33, 50)
    best_all = model_fits(curve, f, 50, 50)
    print(label, "at 10,20,27,30,35,40,45,50,55,60,65,70,75 mm",
          np.round(curve[[10,20,27,30,35,40,45,50,55,60,65,70,75]],3))
    print("fit to 33", round(a,3), round(s,2), np.round(inside,3), "34..50", np.round(outside,3),
          "fit to 50", round(best_all[0],3), round(best_all[1],2), np.round(best_all[2],3),
          "offset sensitivity <=50", round(np.max(np.abs([nanmedian(control[label][ring(k)]) - curve[k] for k in range(1,51)])),3))
    print("nominal 15 deg",round(np.interp(f*np.tan(np.deg2rad(15)),r,curve),3))
    print("zero-shift footprint",np.round(np.nanpercentile(E[(np.abs(X)<=21.9)&(np.abs(Y)<=16.45)], [50,95]),3))

labels = list(holdout)
left, right = (fields[k] for k in labels)
match = np.isfinite(left) & np.isfinite(right)
print("43XL paired on", labels)
for k in [10,20,27,30,35,40,45,50,55]:
    keep = match & ring(k)
    if keep.any():
        print(k, keep.sum(), *(np.round(np.percentile(a[keep],[10,50,90]),3) for a in [left,right,left-right]))
both = np.isfinite(holdout[labels[0]][1]) & np.isfinite(holdout[labels[1]][1])
for label in labels:
    print("held-out",label,both.sum(),[(round(np.median(abs(v[both]-np.median(v[both]))),4),
                                      round(np.percentile(abs(v[both]-np.median(v[both])),95),4)) for v in holdout[label]])

fig, (ax, bx) = plt.subplots(1,2,figsize=(11.8,4.8),layout="constrained")
for name, (label,f) in lenses.items():
    E = fields[label]
    # Include the outer image circle only while at least half of a ring was measured.
    visible = (r <= 45) & np.array([np.isfinite(E[ring(k)]).mean() >= .5 for k in r])
    ax.plot(r[visible],curves[label][visible],label=label,lw=2)
ax.set(xlabel="Image height from shift zero (mm)",ylabel="Green falloff from center (EV)",title="Seven profiles · radial medians to 45 mm",ylim=(-.10,3.7))
ax.legend(fontsize=8,ncol=2)
for label in ["43XL + IIIC","43XL + 2i"]:
    E=fields[label]
    stats=np.array([np.percentile(E[match & ring(k)],[10,50,90]) for k in range(1,51)])
    line,=bx.plot(r[1:51],stats[:,1],label=label,lw=2)
    bx.fill_between(r[1:51],stats[:,0],stats[:,2],color=line.get_color(),alpha=.15)
bx.plot(r[:51],theory(r[:51],43),color="0.3",ls="--",label="Nominal 43 mm cos⁴")
bx.set(xlabel="Image height from shift zero (mm)",ylabel="Green falloff from center (EV)",title="43XL on matched positions · P10–P90")
bx.legend(fontsize=8)
for ax_ in [ax,bx]:
    ax_.grid(alpha=.2)
fig.savefig(figure,dpi=160)

# Direct sensor and normalization sensitivity checks for the filter comparison.
for label in ["43XL + IIIC","43XL + 2i"]:
    raw = holdout[label][0]
    direct = nanmedian(raw[R<2])-raw
    print("direct",label,"centered corner quartets (median, min, max) r>=26",
          np.round(np.nanpercentile(direct[R>=26],[50,0,100]),3))
    print("without fitted offsets", label, [round(nanmedian(control[label][match & ring(k)]),3) for k in [20,27,30,35,40,45,50]])
for k in [20,27,30,35,40,45,50,55]:
    print("paired ring coverage", k, round(np.mean(match[ring(k)]),3))
for name,(label,f) in lenses.items():
    rr=np.arange(1,51)
    deficit=1-2**(-theory(rr,f))
    def loss(a):
        return -np.log2(1-a*deficit)
    y=curves[label][rr]
    a=minimize_scalar(lambda a:rms(loss(a)-y), bounds=(0,(1-1e-8)/deficit.max()),method="bounded").x
    print("linear deficit",label,round(a,3),round(rms(loss(a)-y),3))

# Infinity-focus optical data: effective focal length, back focal distance,
# signed axial position of exit pupil, and pupil magnification from each sheet.
optics = {
    "43XL + IIIC": (44.6, 2.3, -40.6, .961),
    "43XL + 2i": (44.6, 2.3, -40.6, .961),
    "60XL + 2i": (60.0, 3.5, -54.2, .962),
    "80N": (80.3, 64.7, -17.9, 1.027),
    "105 Sironar": (105.0, None, None, None),
    "120AA": (123.6, 102.8, -18.0, .977),
    "120N": (124.9, 104.0, -18.9, .984),
}
with plt.rc_context({"font.family": ["Arial Unicode MS", "DejaVu Sans"]}):
    angle_figure, axes = plt.subplots(1, 2, figsize=(11.6, 5.75), sharey=True)
    angle_figure.subplots_adjust(left=.069, right=.93, top=.76, bottom=.18, wspace=.085)
    colors = plt.rcParams["axes.prop_cycle"].by_key()["color"]
    for i, (label, (focal, back, pupil, magnification)) in enumerate(optics.items()):
        fraction = np.array([np.isfinite(fields[label][ring(k)]).mean() for k in r])
        illumination = 100 * 2**-curves[label]
        distances = [focal]
        if pupil is not None:
            exit_distance = back - pupil
            # Three distances are tabulated to 0.1 mm and magnification to 0.001.
            assert abs(exit_distance - focal * magnification) < .2
            distances.append(exit_distance)
        for ax_, distance in zip(axes, distances):
            degrees = np.rad2deg(np.arctan(r / distance))
            assert np.allclose(distance * np.tan(np.deg2rad(degrees)), r)
            ax_.plot(degrees, np.where(fraction >= .10, illumination, np.nan),
                     color=colors[i], lw=1.8, ls=":")
            ax_.plot(degrees, np.where(fraction >= .50, illumination, np.nan),
                     color=colors[i], lw=2.3, label=label)
            print("angle 20 degrees", label, round(distance, 1),
                  round(np.interp(distance*np.tan(np.deg2rad(20)),r,curves[label]),3))
    angles = np.linspace(0,55,300)
    for ax_ in axes:
        ax_.plot(angles, 100*np.cos(np.deg2rad(angles))**4, color="#303030",
                 lw=1.5, ls="--", label="理想 cos⁴")
        ax_.set(xlim=(0,55), ylim=(-2,103), xticks=np.arange(0,56,10))
        ax_.grid(alpha=.19)
        ax_.spines[["top","right"]].set_visible(False)
    axes[0].set(title="按物方视场半角比较", xlabel="视场半角  α（°）", ylabel="相对中心照度（%）")
    axes[1].set(title="按像方主光线角比较", xlabel="估计入射角  θ（°）")
    ev_axis = axes[1].twinx()
    ticks = [0, .5, 1, 2, 3, 4]
    ev_axis.set(ylim=axes[1].get_ylim(), yticks=100*2**(-np.array(ticks)),
                yticklabels=[f"{x:g}" for x in ticks], ylabel="失光（EV）")
    ev_axis.spines[["top","left"]].set_visible(False)
    angle_figure.suptitle("CFV 100C 实测暗角与离轴角", y=.985, fontsize=18)
    lines, names = axes[0].get_legend_handles_labels()
    angle_figure.legend(lines, names, loc="upper center", bbox_to_anchor=(.5,.926),
                        ncol=8, fontsize=9, frameon=False, columnspacing=1.15)
    angle_figure.text(.07,.035,"实线为至少 50% 环带有测量；同色点线为 10–50%。"
                      "  105 mm 缺少出瞳位置，仅列入左图。",fontsize=10,color=".25")
    angle_figure.savefig(figure.with_name("falloff-angle.png"),dpi=170)
