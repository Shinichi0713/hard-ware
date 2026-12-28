// ============================================================================
// Bounding Box Operations Module (Fixed-Point Q16.16)
// Axis-Aligned Bounding Box (AABB) for 3D spatial queries
// ============================================================================
`ifndef BOUNDING_BOX_SV
`define BOUNDING_BOX_SV

`include "vector3_ops.sv"

package bounding_box;
    import fixed_point_math::*;
    import vector3_ops::*;

    // Bounding box structure
    typedef struct packed {
        vector3_t min_p;
        vector3_t max_p;
        vector3_t center;
        vector3_t size;
    } bbox_t;

    // Create a new bounding box from min and max points
    function automatic bbox_t bbox_new(input vector3_t min_p, input vector3_t max_p);
        bbox_t box;
        box.min_p = min_p;
        box.max_p = max_p;
        box.center = v3_sdiv(v3_add(min_p, max_p), to_fixed(2));
        box.size = v3_sub(max_p, min_p);
        return box;
    endfunction

    // Create an empty (invalid) bounding box
    function automatic bbox_t bbox_empty();
        bbox_t box;
        box.min_p = '{32'h7FFFFFFF, 32'h7FFFFFFF, 32'h7FFFFFFF};
        box.max_p = '{32'h80000000, 32'h80000000, 32'h80000000};
        box.center = '{0, 0, 0};
        box.size = '{0, 0, 0};
        return box;
    endfunction

    // Check if a point is inside the bounding box
    function automatic bit bbox_contains(input bbox_t box, input vector3_t point);
        return (point.x >= box.min_p.x && point.x <= box.max_p.x) &&
               (point.y >= box.min_p.y && point.y <= box.max_p.y) &&
               (point.z >= box.min_p.z && point.z <= box.max_p.z);
    endfunction

    // Expand bounding box to include a point
    function automatic bbox_t bbox_expand(input bbox_t box, input vector3_t point);
        bbox_t result;
        result.min_p.x = fmin(box.min_p.x, point.x);
        result.min_p.y = fmin(box.min_p.y, point.y);
        result.min_p.z = fmin(box.min_p.z, point.z);
        result.max_p.x = fmax(box.max_p.x, point.x);
        result.max_p.y = fmax(box.max_p.y, point.y);
        result.max_p.z = fmax(box.max_p.z, point.z);
        result.center = v3_sdiv(v3_add(result.min_p, result.max_p), to_fixed(2));
        result.size = v3_sub(result.max_p, result.min_p);
        return result;
    endfunction

    // Check if two bounding boxes intersect
    function automatic bit bbox_intersects(input bbox_t a, input bbox_t b);
        return (a.min_p.x <= b.max_p.x && a.max_p.x >= b.min_p.x) &&
               (a.min_p.y <= b.max_p.y && a.max_p.y >= b.min_p.y) &&
               (a.min_p.z <= b.max_p.z && a.max_p.z >= b.min_p.z);
    endfunction

    // Calculate bounding box volume
    function automatic int bbox_volume(input bbox_t box);
        int vol;
        vol = fmul(box.size.x, fmul(box.size.y, box.size.z));
        return vol;
    endfunction

    // Calculate surface area of bounding box
    function automatic int bbox_surface_area(input bbox_t box);
        int xy, yz, zx;
        xy = fmul(box.size.x, box.size.y);
        yz = fmul(box.size.y, box.size.z);
        zx = fmul(box.size.z, box.size.x);
        return (xy + yz + zx) << 1;  // * 2
    endfunction

    // Point to bounding box distance squared
    function automatic int bbox_point_dist_sq(input bbox_t box, input vector3_t point);
        int dx, dy, dz;
        int t;
        // dx = max(min - point, 0, point - max)
        if (point.x < box.min_p.x)
            dx = box.min_p.x - point.x;
        else if (point.x > box.max_p.x)
            dx = point.x - box.max_p.x;
        else
            dx = 0;

        if (point.y < box.min_p.y)
            dy = box.min_p.y - point.y;
        else if (point.y > box.max_p.y)
            dy = point.y - box.max_p.y;
        else
            dy = 0;

        if (point.z < box.min_p.z)
            dz = box.min_p.z - point.z;
        else if (point.z > box.max_p.z)
            dz = point.z - box.max_p.z;
        else
            dz = 0;

        return fmul(dx, dx) + fmul(dy, dy) + fmul(dz, dz);
    endfunction

    // Point to bounding box distance
    function automatic int bbox_point_dist(input bbox_t box, input vector3_t point);
        return fsqrt(bbox_point_dist_sq(box, point));
    endfunction

    // Merge two bounding boxes
    function automatic bbox_t bbox_merge(input bbox_t a, input bbox_t b);
        bbox_t result;
        result.min_p = v3_min(a.min_p, b.min_p);
        result.max_p = v3_max(a.max_p, b.max_p);
        result.center = v3_sdiv(v3_add(result.min_p, result.max_p), to_fixed(2));
        result.size = v3_sub(result.max_p, result.min_p);
        return result;
    endfunction

endpackage

`endif
