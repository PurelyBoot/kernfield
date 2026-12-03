// PlaneGCS is vendored in ThirdParty/PlaneGCS at a pinned LGPL-2.1-or-later
// revision. This narrow C ABI keeps the Swift CAD document independent from
// the solver's C++ types.
#include "../../../ThirdParty/PlaneGCS/src/GCS.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>

// The upstream implementation is intentionally built into this one bridge
// translation unit. The project otherwise has no C++ target and Xcode's
// synchronised Swift source group does not discover files outside it.
#include "../../../ThirdParty/PlaneGCS/src/Geo.cpp"
#include "../../../ThirdParty/PlaneGCS/src/Constraints.cpp"
#include "../../../ThirdParty/PlaneGCS/src/SubSystem.cpp"
#include "../../../ThirdParty/PlaneGCS/src/qp_eq.cpp"
#include "../../../ThirdParty/PlaneGCS/src/GCS.cpp"

namespace {
enum RelationKind {
    Parallel = 1, Perpendicular = 2, Equal = 3, Collinear = 4,
    Coincident = 5, Length = 6, Angle = 7, PositionX = 8, PositionY = 9,
    // Point (firstPoint of the first line) is the midpoint of the second line.
    Midpoint = 10,
    // Distance of the second line's point (secondPoint) from the first line.
    PointLineDistance = 11,
    // Signed angle from the first to the second line, in degrees.
    LineLineAngle = 12,
    // Circles are passed as centre→rim lines (p1 = centre, |p2 − p1| = radius).
    // The first line is tangent to the circle given by the second line.
    LineCircleTangent = 13,
    // The circles given by both lines touch.
    CircleCircleTangent = 14,
    // Both lines have the same (free) length: the two radii of an arc.
    EqualLengthFree = 15
};

void writeError(char* output, int capacity, const char* message) {
    if (!output || capacity <= 0) return;
    std::strncpy(output, message, static_cast<size_t>(capacity - 1));
    output[capacity - 1] = '\0';
}
}

// `heldMask` (optional, one flag per coordinate) keeps coordinates out of the
// unknowns. Interactive dragging holds the dragged endpoints so the solver
// moves the connected geometry instead of pulling the cursor point back.
static int solveLines(
    double* coordinates, int lineCount,
    const int* kinds, const int* firstLines, const int* secondLines,
    const int* firstPoints, const int* secondPoints, const double* values,
    int relationCount, const int* heldMask, int* degreesOfFreedom,
    char* errorBuffer, int errorBufferCapacity
) {
    if (!coordinates || lineCount <= 0 || relationCount < 0) {
        writeError(errorBuffer, errorBufferCapacity, "Invalid PlaneGCS input.");
        return -1;
    }
    try {
        std::vector<GCS::Line> lines(static_cast<size_t>(lineCount));
        for (int index = 0; index < lineCount; ++index) {
            double* point = coordinates + (index * 4);
            lines[index].p1 = GCS::Point(&point[0], &point[1]);
            lines[index].p2 = GCS::Point(&point[2], &point[3]);
        }

        GCS::System system;
        std::vector<double> drivingValues(static_cast<size_t>(std::max(1, relationCount)));
        // Radius unknowns for tangency, linked to the circle's rim point.
        std::vector<double> radiiA(static_cast<size_t>(std::max(1, relationCount)));
        std::vector<double> radiiB(static_cast<size_t>(std::max(1, relationCount)));
        std::vector<GCS::Circle> circles(static_cast<size_t>(std::max(1, relationCount)) * 2);
        GCS::VEC_pD extraUnknowns;
        auto radiusOf = [](GCS::Line& l) { return std::hypot(*l.p2.x - *l.p1.x, *l.p2.y - *l.p1.y); };
        for (int index = 0; index < relationCount; ++index) {
            const int first = firstLines[index];
            const int second = secondLines[index];
            if (first < 0 || first >= lineCount || second < 0 || second >= lineCount) {
                writeError(errorBuffer, errorBufferCapacity, "A relation references a missing sketch line.");
                return -2;
            }
            auto& a = lines[static_cast<size_t>(first)];
            auto& b = lines[static_cast<size_t>(second)];
            drivingValues[static_cast<size_t>(index)] = values[index];
            switch (kinds[index]) {
            case Parallel: system.addConstraintParallel(a, b, index + 1); break;
            case Perpendicular: system.addConstraintPerpendicular(a, b, index + 1); break;
            case Equal: {
                const double dx = *a.p2.x - *a.p1.x;
                const double dy = *a.p2.y - *a.p1.y;
                drivingValues[static_cast<size_t>(index)] = std::hypot(dx, dy);
                system.addConstraintEqualLength(a, b, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            }
            case Collinear:
                system.addConstraintPointOnLine(b.p1, a, index + 1);
                system.addConstraintPointOnLine(b.p2, a, index + 1);
                break;
            case Coincident: {
                GCS::Point& pa = firstPoints[index] == 2 ? a.p2 : a.p1;
                GCS::Point& pb = secondPoints[index] == 2 ? b.p2 : b.p1;
                system.addConstraintP2PCoincident(pa, pb, index + 1);
                break;
            }
            case Length:
                system.addConstraintP2PDistance(a.p1, a.p2, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            case Angle:
                drivingValues[static_cast<size_t>(index)] *= M_PI / 180.0;
                system.addConstraintP2PAngle(a.p1, a.p2, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            case PositionX:
                system.addConstraintCoordinateX(firstPoints[index] == 2 ? a.p2 : a.p1, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            case PositionY:
                system.addConstraintCoordinateY(firstPoints[index] == 2 ? a.p2 : a.p1, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            case Midpoint:
                system.addConstraintP2PSymmetric(b.p1, b.p2, firstPoints[index] == 2 ? a.p2 : a.p1, index + 1);
                break;
            case PointLineDistance:
                system.addConstraintP2LDistance(secondPoints[index] == 2 ? b.p2 : b.p1, a, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            case LineCircleTangent: {
                radiiB[static_cast<size_t>(index)] = radiusOf(b);
                double* rad = &radiiB[static_cast<size_t>(index)];
                system.addConstraintP2PDistance(b.p1, b.p2, rad, index + 1);
                GCS::Circle& circle = circles[static_cast<size_t>(index) * 2];
                circle.center = b.p1;
                circle.rad = rad;
                system.addConstraintTangent(a, circle, index + 1);
                extraUnknowns.push_back(rad);
                break;
            }
            case CircleCircleTangent: {
                radiiA[static_cast<size_t>(index)] = radiusOf(a);
                radiiB[static_cast<size_t>(index)] = radiusOf(b);
                double* ra = &radiiA[static_cast<size_t>(index)];
                double* rb = &radiiB[static_cast<size_t>(index)];
                system.addConstraintP2PDistance(a.p1, a.p2, ra, index + 1);
                system.addConstraintP2PDistance(b.p1, b.p2, rb, index + 1);
                GCS::Circle& first = circles[static_cast<size_t>(index) * 2];
                GCS::Circle& second = circles[static_cast<size_t>(index) * 2 + 1];
                first.center = a.p1; first.rad = ra;
                second.center = b.p1; second.rad = rb;
                system.addConstraintTangent(first, second, index + 1);
                extraUnknowns.push_back(ra);
                extraUnknowns.push_back(rb);
                break;
            }
            case EqualLengthFree: {
                radiiA[static_cast<size_t>(index)] = radiusOf(a);
                double* length = &radiiA[static_cast<size_t>(index)];
                system.addConstraintP2PDistance(a.p1, a.p2, length, index + 1);
                system.addConstraintP2PDistance(b.p1, b.p2, length, index + 1);
                extraUnknowns.push_back(length);
                break;
            }
            case LineLineAngle:
                drivingValues[static_cast<size_t>(index)] *= M_PI / 180.0;
                system.addConstraintL2LAngle(a, b, &drivingValues[static_cast<size_t>(index)], index + 1);
                break;
            default:
                writeError(errorBuffer, errorBufferCapacity, "The selected relation is not available in PlaneGCS yet.");
                return -3;
            }
        }
        // PlaneGCS deliberately separates geometry storage from the set of
        // unknowns. Register every endpoint coordinate, otherwise it can
        // inspect the constraints but has no variable it may move.
        GCS::VEC_pD parameters;
        parameters.reserve(static_cast<size_t>(lineCount * 4));
        for (int index = 0; index < lineCount * 4; ++index) {
            if (heldMask && heldMask[index] != 0) continue;
            parameters.push_back(coordinates + index);
        }
        parameters.insert(parameters.end(), extraUnknowns.begin(), extraUnknowns.end());
        if (parameters.empty()) {
            if (degreesOfFreedom) *degreesOfFreedom = 0;
            return 0;
        }
        system.declareUnknowns(parameters);
        const int status = system.solve(parameters, true, GCS::DogLeg);
        system.diagnose(GCS::DogLeg);
        if (degreesOfFreedom) *degreesOfFreedom = system.dofsNumber();
        if (status != GCS::Success && status != GCS::Converged) {
            writeError(errorBuffer, errorBufferCapacity, "PlaneGCS could not converge for this sketch.");
            return status + 1;
        }
        system.applySolution();
        return 0;
    } catch (...) {
        writeError(errorBuffer, errorBufferCapacity, "PlaneGCS stopped while solving the sketch.");
        return -99;
    }
}

extern "C" int kernfield_planegcs_solve_lines(
    double* coordinates, int lineCount,
    const int* kinds, const int* firstLines, const int* secondLines,
    const int* firstPoints, const int* secondPoints, const double* values,
    int relationCount, int* degreesOfFreedom,
    char* errorBuffer, int errorBufferCapacity
) {
    return solveLines(coordinates, lineCount, kinds, firstLines, secondLines, firstPoints, secondPoints,
                      values, relationCount, nullptr, degreesOfFreedom, errorBuffer, errorBufferCapacity);
}

extern "C" int kernfield_planegcs_solve_lines_held(
    double* coordinates, int lineCount,
    const int* kinds, const int* firstLines, const int* secondLines,
    const int* firstPoints, const int* secondPoints, const double* values,
    int relationCount, const int* heldMask, int* degreesOfFreedom,
    char* errorBuffer, int errorBufferCapacity
) {
    return solveLines(coordinates, lineCount, kinds, firstLines, secondLines, firstPoints, secondPoints,
                      values, relationCount, heldMask, degreesOfFreedom, errorBuffer, errorBufferCapacity);
}
