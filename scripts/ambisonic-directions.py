# SPDX-License-Identifier: GPL-3.0-or-later
"""Reproduce the 5.1 and 7.1 horizontal matrices and compare against folded
7.1.4. Requires NumPy and SciPy. Positive azimuth points left.

Zotter & Frank, Ambisonics (2019), ch. 4. Use the Legendre addition theorem
for the original projection, independent of the ACN implementation. Fit a
constant-energy circular decoder to each irregular ring, starting at 2D max-rE.
"""
import numpy as np
from numpy import cos, sin, pi, sqrt, radians as rad
from numpy.polynomial.legendre import legval
from scipy.optimize import least_squares


def folded(order, speakers, az):
    # FL FR C BL BR SL SR TFL TFR TBL TBR. Omit the silent LFE throughout.
    angles = rad([30, -30, 0, 135, -135, 90, -90, 45, -45, 135, -135])
    el = rad([0]*7 + [45]*4)
    x = cos(rad(137.9 / (order + 1.51)))
    weights = [(2*n+1)*legval(x, [0]*n + [1]) for n in range(order+1)]
    front = legval(cos(angles)*cos(el), weights)
    g = legval(cos(angles-az)*cos(el), weights) / np.linalg.norm(front)
    f = g[:2] + sqrt(.5)*g[7:9]
    if len(speakers) == 5:
        return np.r_[f, g[2], g[5:7] + sqrt(.5)*(g[3:5]+g[9:])]
    return np.r_[f, g[2], g[5:7], g[3:5] + sqrt(.5)*g[9:]]


def fuma(axes, speakers, az):
    # FuMa W has amplitude 1/sqrt(2), X is front, Y is left, Z is zero.
    corners = np.array([[1, 1], [1, -1], [-1, 1], [-1, -1]])
    xy = corners @ [cos(az), sin(az)]
    if axes == 3:
        g = 1/sqrt(8) + xy/4
    else:
        g = .25 + xy/sqrt(48)
        g[:2] *= 1 + sqrt(.5)
        g[2:] *= sqrt(2) if len(speakers) == 5 else 1 + sqrt(.5)
    return np.r_[g[:2], 0, np.zeros(len(speakers)-5), g[2:]]


def basis(angles, order):
    values = [np.ones_like(angles)]
    for n in range(1, order+1):
        values.extend([sqrt(2)*sin(n*angles), sqrt(2)*cos(n*angles)])
    return np.array(values).T


def fit(order, speakers):
    az = rad(np.arange(0, 360, 3))
    sign = np.ones(2*order+1)
    sign[1::2] = -1
    delta = speakers - az[:, None]
    harmonic = basis(az, order)

    def rows(x):
        d = x.reshape(-1, 2*order+1)
        result = [d[0], d[0]*sign, d[1]*sign.clip(min=0)]
        for r in d[2:]:
            result.extend([r, r*sign])
        return np.array(result)

    def cost(x):
        g = harmonic @ rows(x).T
        energy = (g*g).sum(axis=1)
        transverse = (g*g*sin(delta)).sum(axis=1)
        # Penalize energy ripple, transverse energy, large coefficients,
        # distant and out-of-phase lobes. Favor the intended speaker at
        # center, front left and side, with mirror symmetry for the right.
        front, left, side, back = g[[0, 10, 30, 60]]
        competitor = max(side[0], side[5] if len(speakers) == 7 else 0)
        return np.r_[17*(energy-1), 5*transverse, .1*x,
                     25*min(0, left[0]-left[2]-.04),
                     (g*(1-cos(delta))).ravel(), .8*g.clip(max=0).ravel(),
                     30*min(0, front[2]-front[0]-.07), 22*front[3:],
                     30*min(0, side[3]-competitor-.12), 42*transverse[30], 5*back[:3]]

    w = cos((np.arange(1, 2*order+2)//2)*pi/(2*order+2))
    indices = [0, 2, 3] + ([5] if len(speakers) == 7 else [])
    start = basis(speakers[indices], order)*w/sqrt(len(speakers))/np.linalg.norm(w)
    solution = least_squares(cost, start.flatten(), ftol=1e-10, max_nfev=150)
    assert solution.success
    # Convert orthonormal circular coefficients to sectoral SN3D.
    scales = [1, 1, sqrt(3)/2, sqrt(5/8)]
    scale = [1] + [sqrt(2)/scales[n] for n in range(1, order+1) for _ in range(2)]
    matrix = rows(solution.x)
    print('SN3D rows FL C SL [BL]', (matrix[indices]*scale).round(7).tolist())
    return matrix


def report(order, speakers):
    matrix = fit(order, speakers)
    az = rad(np.arange(360))
    original = np.array([folded(order, speakers, a) for a in az])
    direct = basis(az, order) @ matrix.T
    cases = [('fold', original), ('direct', direct)]
    if order == 1:
        for axes in (3, 4):
            cases.append((f'FuMa{axes}', np.array([fuma(axes, speakers, a) for a in az])))
    for name, g in cases:
        energy = (g*g).sum(axis=1)
        vector = (g*g) @ np.exp(1j*speakers) / energy
        error = np.abs(np.angle(vector*np.exp(-1j*az), deg=True))
        db = 10*np.log10(energy)
        print(len(speakers), order, name, 'energy dB min/max, RMS error, peak',
              np.round([db.min(), db.max(), np.mean(error**2)**.5, np.abs(g).max()], 4))
        for i in (0, 90, 180, 270):
            print(i, g[i].round(6).tolist(), 'dB/error/rE',
                  np.round([db[i], error[i], abs(vector[i])], 4))


if __name__ == '__main__':
    for ring in (rad([30, -30, 0, 110, -110]), rad([30, -30, 0, 90, -90, 135, -135])):
        for degree in (1, 2, 3):
            report(degree, ring)
