// ============================================================================
// BVH (Bounding Volume Hierarchy) Engine for Ray-Triangle Intersection
// Fixed-Point Q16.16, Pipelined Architecture
// ============================================================================
`ifndef BVH_ENGINE_SV
`define BVH_ENGINE_SV

`include "triangle_ops.sv"

module bvh_engine #(
    parameter int MAX_TRIANGLES = 512,
    parameter int MAX_NODES     = 1024,
    parameter int LEAF_SIZE     = 4
)(
    input  logic        clk,
    input  logic        rst_n,

    // Build interface
    input  logic        build_start,
    output logic        build_busy,
    output logic        build_done,

    // Triangle data input (during build)
    input  logic                        tri_wr_en,
    input  logic [$clog2(MAX_TRIANGLES)-1:0] tri_wr_addr,
    input  vector3_t                    tri_v0,
    input  vector3_t                    tri_v1,
    input  vector3_t                    tri_v2,

    // Number of triangles
    input  logic [$clog2(MAX_TRIANGLES):0] num_triangles,

    // Raycast interface
    input  logic        ray_valid,
    input  ray_t        ray_in,
    output logic        ray_hit,
    output int          ray_t,
    output int          ray_tri_id,
    output logic        ray_done,

    // Status
    output logic [$clog2(MAX_NODES):0] node_count,
    output logic [$clog2(MAX_NODES):0] leaf_count,
    output logic [7:0]                 max_depth
);

    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;
    import triangle_ops::*;

    // -------------------------------------------------------------------------
    // BVH Node structure (packed for memory efficiency)
    // -------------------------------------------------------------------------
    typedef struct packed {
        bbox_t      bounds;       // 6 * 32 bits = 192 bits
        int         left_child;   // 32 bits (index, -1 = leaf)
        int         right_child;  // 32 bits
        int         tri_start;    // 32 bits (start triangle index for leaf)
        int         tri_count;    // 32 bits
        bit         is_leaf;      // 1 bit
    } bvh_node_t;

    // Node memory
    bvh_node_t node_mem [MAX_NODES];

    // Triangle vertex memory (for raycast)
    vector3_t tri_v0_mem [MAX_TRIANGLES];
    vector3_t tri_v1_mem [MAX_TRIANGLES];
    vector3_t tri_v2_mem [MAX_TRIANGLES];

    // Triangle centroid memory (for build)
    vector3_t tri_centroid_mem [MAX_TRIANGLES];

    // Temporary arrays for build (simplified: use indices)
    int tri_indices [MAX_TRIANGLES];

    // -------------------------------------------------------------------------
    // Build state machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        BUILD_IDLE,
        BUILD_LOAD_TRIANGLES,
        BUILD_COMPUTE_CENTROIDS,
        BUILD_INIT_INDICES,
        BUILD_RECURSIVE_SPLIT,
        BUILD_DONE_STATE
    } build_state_t;

    build_state_t build_state;

    // Build stack (simplified iterative build)
    typedef struct packed {
        int node_idx;
        int start;
        int end;
        int depth;
    } build_stack_entry_t;

    build_stack_entry_t build_stack [16];  // Max depth 16
    logic [3:0]         build_stack_ptr;

    // Build counters
    logic [$clog2(MAX_TRIANGLES):0] build_tri_counter;
    logic [$clog2(MAX_NODES):0]     build_node_counter;
    logic [$clog2(MAX_TRIANGLES):0] build_leaf_counter;
    logic [7:0]                     build_max_depth;

    // -------------------------------------------------------------------------
    // Raycast state machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        RAY_IDLE,
        RAY_TRAVERSE,
        RAY_TEST_TRIANGLE,
        RAY_NEXT_NODE,
        RAY_DONE_STATE
    } ray_state_t;

    ray_state_t ray_state;

    // Ray traversal stack
    int ray_stack [32];
    logic [4:0] ray_stack_ptr;

    // Current ray and closest hit
    ray_t       current_ray;
    int         closest_t;
    int         closest_tri_id;
    bit         has_hit;

    // Current node being traversed
    int         current_node_idx;
    bvh_node_t  current_node;

    // Triangle test registers
    vector3_t   test_v0, test_v1, test_v2;
    rayhit_t    tri_hit_result;
    int         tri_test_idx;
    int         tri_test_end;

    // -------------------------------------------------------------------------
    // Build FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            build_state <= BUILD_IDLE;
            build_busy  <= 0;
            build_done  <= 0;
            build_stack_ptr <= 0;
            build_node_counter <= 0;
            build_leaf_counter <= 0;
            build_max_depth <= 0;
        end else begin
            case (build_state)
                BUILD_IDLE: begin
                    if (build_start) begin
                        build_state <= BUILD_LOAD_TRIANGLES;
                        build_busy <= 1;
                        build_done <= 0;
                        build_tri_counter <= 0;
                        build_node_counter <= 0;
                        build_leaf_counter <= 0;
                        build_max_depth <= 0;
                        build_stack_ptr <= 0;
                    end
                end

                BUILD_LOAD_TRIANGLES: begin
                    if (tri_wr_en) begin
                        tri_v0_mem[tri_wr_addr] <= tri_v0;
                        tri_v1_mem[tri_wr_addr] <= tri_v1;
                        tri_v2_mem[tri_wr_addr] <= tri_v2;
                        tri_indices[tri_wr_addr] <= tri_wr_addr;
                    end
                    if (!tri_wr_en && build_tri_counter >= num_triangles) begin
                        build_state <= BUILD_COMPUTE_CENTROIDS;
                        build_tri_counter <= 0;
                    end else if (tri_wr_en) begin
                        build_tri_counter <= build_tri_counter + 1;
                    end
                end

                BUILD_COMPUTE_CENTROIDS: begin
                    if (build_tri_counter < num_triangles) begin
                        tri_centroid_mem[build_tri_counter] <= triangle_centroid(
                            tri_v0_mem[build_tri_counter],
                            tri_v1_mem[build_tri_counter],
                            tri_v2_mem[build_tri_counter]
                        );
                        build_tri_counter <= build_tri_counter + 1;
                    end else begin
                        build_state <= BUILD_INIT_INDICES;
                        // Initialize root node
                        node_mem[0].left_child <= -1;
                        node_mem[0].right_child <= -1;
                        node_mem[0].tri_start <= 0;
                        node_mem[0].tri_count <= num_triangles;
                        node_mem[0].is_leaf <= 0;
                        build_node_counter <= 1;
                        // Push root to stack
                        build_stack[0] <= '{0, 0, num_triangles, 0};
                        build_stack_ptr <= 1;
                    end
                end

                BUILD_INIT_INDICES: begin
                    build_state <= BUILD_RECURSIVE_SPLIT;
                end

                BUILD_RECURSIVE_SPLIT: begin
                    if (build_stack_ptr > 0) begin
                        build_stack_ptr <= build_stack_ptr - 1;
                        // Pop entry
                        automatic build_stack_entry_t entry = build_stack[build_stack_ptr - 1];
                        automatic int start = entry.start;
                        automatic int end_p = entry.end;
                        automatic int node_idx = entry.node_idx;
                        automatic int depth = entry.depth;

                        if (depth > build_max_depth)
                            build_max_depth <= depth;

                        // Compute node bounds
                        automatic bbox_t node_bounds = bbox_empty();
                        for (int i = start; i < end_p; i = i + 1) begin
                            int tidx = tri_indices[i];
                            node_bounds = bbox_expand(node_bounds, tri_v0_mem[tidx]);
                            node_bounds = bbox_expand(node_bounds, tri_v1_mem[tidx]);
                            node_bounds = bbox_expand(node_bounds, tri_v2_mem[tidx]);
                        end
                        node_mem[node_idx].bounds <= node_bounds;

                        // Leaf condition
                        if ((end_p - start) <= LEAF_SIZE || depth >= 16) begin
                            node_mem[node_idx].is_leaf <= 1;
                            node_mem[node_idx].tri_start <= start;
                            node_mem[node_idx].tri_count <= end_p - start;
                            build_leaf_counter <= build_leaf_counter + 1;
                        end else begin
                            // Find split axis (longest dimension)
                            automatic vector3_t size = node_bounds.size;
                            automatic int axis = 0;
                            if (size.y > size.x && size.y > size.z)
                                axis = 1;
                            else if (size.z > size.x && size.z > size.y)
                                axis = 2;

                            // Sort indices by centroid on axis (simplified: bubble sort partition)
                            automatic int mid = (start + end_p) / 2;

                            // Simple partition around median (not full sort)
                            for (int i = start; i < end_p - 1; i = i + 1) begin
                                for (int j = i + 1; j < end_p; j = j + 1) begin
                                    int coord_i, coord_j;
                                    case (axis)
                                        0: begin coord_i = tri_centroid_mem[tri_indices[i]].x; coord_j = tri_centroid_mem[tri_indices[j]].x; end
                                        1: begin coord_i = tri_centroid_mem[tri_indices[i]].y; coord_j = tri_centroid_mem[tri_indices[j]].y; end
                                        default: begin coord_i = tri_centroid_mem[tri_indices[i]].z; coord_j = tri_centroid_mem[tri_indices[j]].z; end
                                    endcase
                                    if (coord_i > coord_j) begin
                                        automatic int tmp = tri_indices[i];
                                        tri_indices[i] = tri_indices[j];
                                        tri_indices[j] = tmp;
                                    end
                                end
                            end

                            // Create children
                            automatic int left_idx = build_node_counter;
                            automatic int right_idx = build_node_counter + 1;
                            build_node_counter <= build_node_counter + 2;

                            node_mem[node_idx].left_child <= left_idx;
                            node_mem[node_idx].right_child <= right_idx;
                            node_mem[node_idx].is_leaf <= 0;

                            // Push children to stack
                            build_stack[build_stack_ptr - 1] <= '{right_idx, mid, end_p, depth + 1};
                            build_stack[build_stack_ptr] <= '{left_idx, start, mid, depth + 1};
                            build_stack_ptr <= build_stack_ptr + 1;
                        end
                    end else begin
                        build_state <= BUILD_DONE_STATE;
                    end
                end

                BUILD_DONE_STATE: begin
                    build_busy <= 0;
                    build_done <= 1;
                    node_count <= build_node_counter;
                    leaf_count <= build_leaf_counter;
                    max_depth <= build_max_depth;
                    build_state <= BUILD_IDLE;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Raycast FSM
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ray_state <= RAY_IDLE;
            ray_hit <= 0;
            ray_t <= 0;
            ray_tri_id <= -1;
            ray_done <= 0;
            ray_stack_ptr <= 0;
            has_hit <= 0;
            closest_t <= 32'h7FFFFFFF;
        end else begin
            case (ray_state)
                RAY_IDLE: begin
                    ray_done <= 0;
                    if (ray_valid) begin
                        current_ray <= ray_in;
                        ray_state <= RAY_TRAVERSE;
                        ray_stack_ptr <= 0;
                        ray_stack[0] <= 0;  // Push root
                        ray_stack_ptr <= 1;
                        closest_t <= 32'h7FFFFFFF;
                        has_hit <= 0;
                        closest_tri_id <= -1;
                    end
                end

                RAY_TRAVERSE: begin
                    if (ray_stack_ptr == 0) begin
                        ray_state <= RAY_DONE_STATE;
                    end else begin
                        ray_stack_ptr <= ray_stack_ptr - 1;
                        current_node_idx <= ray_stack[ray_stack_ptr - 1];
                        current_node <= node_mem[ray_stack[ray_stack_ptr - 1]];
                        ray_state <= RAY_TEST_TRIANGLE;
                    end
                end

                RAY_TEST_TRIANGLE: begin
                    // Check ray-box intersection
                    if (rayIntersectsBox(current_ray, current_node.bounds)) begin
                        if (current_node.is_leaf) begin
                            // Test all triangles in leaf
                            tri_test_idx <= current_node.tri_start;
                            tri_test_end <= current_node.tri_start + current_node.tri_count;
                            ray_state <= RAY_NEXT_NODE;
                        end else begin
                            // Push children (closer one first based on distance)
                            int left_dist = bbox_point_dist_sq(node_mem[current_node.left_child].bounds, current_ray.origin);
                            int right_dist = bbox_point_dist_sq(node_mem[current_node.right_child].bounds, current_ray.origin);
                            if (left_dist < right_dist) begin
                                ray_stack[ray_stack_ptr] <= current_node.right_child;
                                ray_stack[ray_stack_ptr + 1] <= current_node.left_child;
                            end else begin
                                ray_stack[ray_stack_ptr] <= current_node.left_child;
                                ray_stack[ray_stack_ptr + 1] <= current_node.right_child;
                            end
                            ray_stack_ptr <= ray_stack_ptr + 2;
                            ray_state <= RAY_TRAVERSE;
                        end
                    end else begin
                        ray_state <= RAY_TRAVERSE;
                    end
                end

                RAY_NEXT_NODE: begin
                    if (tri_test_idx < tri_test_end) begin
                        int tidx = tri_indices[tri_test_idx];
                        tri_hit_result <= ray_triangle_intersect(
                            current_ray,
                            tri_v0_mem[tidx],
                            tri_v1_mem[tidx],
                            tri_v2_mem[tidx]
                        );
                        if (tri_hit_result.hit && tri_hit_result.t < closest_t && tri_hit_result.t > 0) begin
                            closest_t <= tri_hit_result.t;
                            closest_tri_id <= tidx;
                            has_hit <= 1;
                        end
                        tri_test_idx <= tri_test_idx + 1;
                    end else begin
                        ray_state <= RAY_TRAVERSE;
                    end
                end

                RAY_DONE_STATE: begin
                    ray_hit <= has_hit;
                    ray_t <= closest_t;
                    ray_tri_id <= closest_tri_id;
                    ray_done <= 1;
                    ray_state <= RAY_IDLE;
                end
            endcase
        end
    end

endmodule

`endif
