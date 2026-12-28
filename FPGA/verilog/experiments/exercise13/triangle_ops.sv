// ============================================================================
// Triangle Operations Module (Fixed-Point Q16.16)
// Triangle area, normal, and ray-triangle intersection (Möller-Trumbore)
// ============================================================================
`ifndef TRIANGLE_OPS_SV
`define TRIANGLE_OPS_SV

`include "vector3_ops.sv"
`include "bounding_box.sv"

package triangle_ops;
    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;

    // Triangle structure (3 vertex indices)
    typedef struct packed {
        int v0;
        int v1;
        int v2;
    } triangle_t;

    // Ray structure
    typedef struct packed {
        vector3_t origin;
        vector3_t direction;
    } ray_t;

    // Raycast result
    typedef struct packed {
        bit       hit;
        int       t;          // distance along ray
        vector3_t point;      // intersection point
        int       u;          // barycentric u
        int       v;          // barycentric v
    } rayhit_t;

    // Calculate triangle area (0.5 * |cross(edge1, edge2)|)
    function automatic int triangle_area(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        vector3_t edge1, edge2, cross;
        int area_sq;
        edge1 = v3_sub(v1, v0);
        edge2 = v3_sub(v2, v0);
        cross = v3_cross(edge1, edge2);
        area_sq = v3_len_sq(cross);
        // area = sqrt(area_sq) * 0.5
        return fmul(fsqrt(area_sq), FIXED_HALF);
    endfunction

    // Calculate triangle normal (unnormalized cross product)
    function automatic vector3_t triangle_normal(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        vector3_t edge1, edge2;
        edge1 = v3_sub(v1, v0);
        edge2 = v3_sub(v2, v0);
        return v3_cross(edge1, edge2);
    endfunction

    // Calculate triangle normal (normalized)
    function automatic vector3_t triangle_normal_norm(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        vector3_t n;
        n = triangle_normal(v0, v1, v2);
        return v3_normalize(n);
    endfunction

    // Calculate triangle centroid
    function automatic vector3_t triangle_centroid(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        vector3_t sum;
        sum = v3_add(v3_add(v0, v1), v2);
        return v3_sdiv(sum, to_fixed(3));
    endfunction

    // Calculate triangle perimeter
    function automatic int triangle_perimeter(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        int a, b, c;
        a = v3_dist(v0, v1);
        b = v3_dist(v1, v2);
        c = v3_dist(v2, v0);
        return a + b + c;
    endfunction

    // Calculate triangle bounding box
    function automatic bbox_t triangle_bbox(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        vector3_t min_p, max_p;
        min_p.x = fmin(fmin(v0.x, v1.x), v2.x);
        min_p.y = fmin(fmin(v0.y, v1.y), v2.y);
        min_p.z = fmin(fmin(v0.z, v1.z), v2.z);
        max_p.x = fmax(fmax(v0.x, v1.x), v2.x);
        max_p.y = fmax(fmax(v0.y, v1.y), v2.y);
        max_p.z = fmax(fmax(v0.z, v1.z), v2.z);
        return bbox_new(min_p, max_p);
    endfunction

    // Möller–Trumbore ray-triangle intersection
    // Returns hit result with distance t and barycentric coordinates
    function automatic rayhit_t ray_triangle_intersect(
        input ray_t ray,
        input vector3_t v0,
        input vector3_t v1,
        input vector3_t v2
    );
        rayhit_t result;
        vector3_t edge1, edge2, h, s, q;
        int a, f, u, v, t;
        int eps = 1 << 6;  // Small epsilon in Q16.16 (~0.0015)

        result.hit = 0;
        result.t = 0;

        edge1 = v3_sub(v1, v0);
        edge2 = v3_sub(v2, v0);
        h = v3_cross(ray.direction, edge2);
        a = v3_dot(edge1, h);

        // Parallel or back-facing
        if (a > -eps && a < eps) begin
            return result;
        end

        f = fdiv(FIXED_ONE, a);
        s = v3_sub(ray.origin, v0);
        u = fmul(f, v3_dot(s, h));

        if (u < 0 || u > FIXED_ONE) begin
            return result;
        end

        q = v3_cross(s, edge1);
        v = fmul(f, v3_dot(ray.direction, q));

        if (v < 0 || u + v > FIXED_ONE) begin
            return result;
        end

        t = fmul(f, v3_dot(edge2, q));

        if (t > eps) begin
            result.hit = 1;
            result.t = t;
            result.point = v3_add(ray.origin, v3_smul(ray.direction, t));
            result.u = u;
            result.v = v;
        end

        return result;
    endfunction

    // Check if triangle is degenerate (area < epsilon)
    function automatic bit triangle_is_degenerate(
        input vector3_t v0,
        input vector3_t v1,
        input vector3_t v2,
        input int epsilon
    );
        int area;
        area = triangle_area(v0, v1, v2);
        return area < epsilon;
    endfunction

    // Calculate triangle quality (1.0 = perfect equilateral)
    function automatic int triangle_quality(input vector3_t v0, input vector3_t v1, input vector3_t v2);
        int area;
        int a, b, c;
        int denom;
        int quality;
        int sqrt3;

        sqrt3 = 32'd113512;  // sqrt(3) * 65536 ≈ 113512

        area = triangle_area(v0, v1, v2);
        a = v3_dist_sq(v0, v1);
        b = v3_dist_sq(v1, v2);
        c = v3_dist_sq(v2, v0);

        denom = a + b + c;
        if (denom == 0) return 0;

        // quality = (4 * sqrt(3) * area) / (a^2 + b^2 + c^2)
        quality = fdiv(fmul(fmul(4 << FRAC_BITS, sqrt3), area), denom);
        return quality;
    endfunction

endpackage

`endif
