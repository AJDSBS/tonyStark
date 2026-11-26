import Foundation

/// A small dense Levenberg-Marquardt least-squares solver with a forward-difference Jacobian. Enough for the screen
/// calibration's few dozen parameters and few hundred residuals.
public enum LevenbergMarquardt {
    public struct Result {
        public var parameters: [Double]
        /// Half the sum of squared residuals.
        public var cost: Double
        public var iterations: Int
        public var converged: Bool
        /// The Gauss-Newton normal matrix at the solution, row-major, for uncertainty estimates.
        public var normal: [Double]
    }

    public static func minimize(_ initial: [Double], maxIterations: Int = 200, tolerance: Double = 1e-10,
                                residuals: ([Double]) -> [Double]) -> Result {
        var x = initial
        let n = x.count
        var r = residuals(x)
        var cost = 0.5 * r.reduce(0) { $0 + $1 * $1 }
        var lambda = 1e-3
        var iterations = 0
        var converged = false
        var normal = [Double](repeating: 0, count: n * n)
        guard cost.isFinite else { return Result(parameters: x, cost: cost, iterations: 0, converged: false, normal: normal) }
        while iterations < maxIterations {
            iterations += 1
            let m = r.count
            var jacobian = [Double](repeating: 0, count: m * n)
            for j in 0..<n {
                let h = 1e-6 * max(1, abs(x[j]))
                var shifted = x
                shifted[j] += h
                let rj = residuals(shifted)
                for i in 0..<m { jacobian[i * n + j] = (rj[i] - r[i]) / h }
            }
            var jtj = [Double](repeating: 0, count: n * n), jtr = [Double](repeating: 0, count: n)
            for i in 0..<m {
                let row = i * n
                for a in 0..<n {
                    let ja = jacobian[row + a]
                    guard ja != 0 else { continue }
                    jtr[a] += ja * r[i]
                    for b in a..<n { jtj[a * n + b] += ja * jacobian[row + b] }
                }
            }
            for a in 0..<n { for b in 0..<a { jtj[a * n + b] = jtj[b * n + a] } }
            normal = jtj
            var improved = false
            while lambda < 1e12 {
                var damped = jtj
                for a in 0..<n { damped[a * n + a] += lambda * max(jtj[a * n + a], 1e-9) }
                guard let step = LinearAlgebra.solveSPD(damped, jtr.map { -$0 }, n: n) else { lambda *= 10; continue }
                let candidate = zip(x, step).map(+)
                let rc = residuals(candidate)
                let costCandidate = 0.5 * rc.reduce(0) { $0 + $1 * $1 }
                if costCandidate.isFinite, costCandidate < cost {
                    let relative = (cost - costCandidate) / max(cost, 1e-300)
                    let stepSize = sqrt(step.reduce(0) { $0 + $1 * $1 })
                    x = candidate; r = rc; cost = costCandidate
                    lambda = max(1e-12, lambda / 5)
                    improved = true
                    if relative < tolerance || stepSize < 1e-12 { converged = true }
                    break
                }
                lambda *= 10
            }
            if !improved { converged = true; break }
            if converged { break }
        }
        return Result(parameters: x, cost: cost, iterations: iterations, converged: converged, normal: normal)
    }
}
