// ============================================================================
// Mesh Analysis Engine (Fixed-Point Q16.16)
// Pipelined hardware module for 3D mesh geometric analysis
// ============================================================================
`ifndef MESH_ANALYZER_ENGINE_SV
`define MESH_ANALYZER_ENGINE_SV

`include "vector3_ops.sv"
`include "bounding_box.sv"
`include "triangle_ops.sv"

module mesh_analyzer_engine #(
    parameter int MAX_VERTICES  = 1024,
    parameter int MAX_TRIANGLES = 2048
)(
    input  logic        clk,
    input  logic        rst_n,
    input  logic        start,
    output logic        busy,
    output logic        done,

    // Vertex memory interface (write)
    input  logic                    vertex_wr_en,
    input  logic [$clog2(MAX_VERTICES)-1:0] vertex_wr_addr,
    input  vector3_t                vertex_wr_data,

    // Triangle index memory interface (write)
    input  logic                    tri_wr_en,
    input  logic [$clog2(MAX_TRIANGLES)-1:0] tri_wr_addr,
    input  triangle_t               tri_wr_data,

    // Configuration
    input  logic [$clog2(MAX_VERTICES):0]  num_vertices,
    input  logic [$clog2(MAX_TRIANGLES):0] num_triangles,

    // Analysis results (valid when done)
    output bbox_t       result_bbox,
    output vector3_t    result_centroid,
    output int          result_surface_area,
    output int          result_volume,
    output int          result_compactness,
    output int          result_avg_normal_x,
    output int          result_avg_normal_y,
    output int          result_avg_normal_z,
    output int          result_vertex_count,
    output int          result_triangle_count,
    output int          result_edge_count
);

    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;
    import triangle_ops::*;

    // -------------------------------------------------------------------------
    // Internal memories
    // -------------------------------------------------------------------------
    vector3_t vertex_mem [MAX_VERTICES];
    triangle_t triangle_mem [MAX_TRIANGLES];

    // -------------------------------------------------------------------------
    // State machine
    // -------------------------------------------------------------------------
    typedef enum logic [3:0] {
        ST_IDLE,
        ST_BBOX_INIT,
        ST_BBOX_LOOP,
        ST_CENTROID_INIT,
        ST_CENTROID_LOOP,
        ST_SURFACE_INIT,
        ST_SURFACE_LOOP,
        ST_VOLUME_INIT,
        ST_VOLUME_LOOP,
        ST_NORMAL_INIT,
        ST_NORMAL_LOOP,
        ST_EDGE_INIT,
        ST_EDGE_LOOP,
        ST_COMPACTNESS,
        ST_DONE
    } state_t;

    state_t state, next_state;

    // -------------------------------------------------------------------------
    // Counters and accumulators
    // -------------------------------------------------------------------------
    logic [$clog2(MAX_VERTICES):0]  v_counter;
    logic [$clog2(MAX_TRIANGLES):0] t_counter;
    logic [$clog2(MAX_TRIANGLES):0] e_counter;

    bbox_t      acc_bbox;
    vector3_t   acc_centroid;
    int         acc_surface_area;
    int         acc_volume;
    vector3_t   acc_normal;

    // Edge tracking (simplified: count unique edges)
    logic [MAX_TRIANGLES*3-1:0] edge_valid;  // Simplified edge tracking

    // -------------------------------------------------------------------------
    // Vertex read pipeline registers
    // -------------------------------------------------------------------------
    vector3_t v0_reg, v1_reg, v2_reg;
    vector3_t edge1_reg, edge2_reg, cross_reg;

    // -------------------------------------------------------------------------
    // Sequential logic
    // -------------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;
            busy  <= 0;
            done  <= 0;
        end else begin
            state <= next_state;

            case (state)
                ST_IDLE: begin
                    if (start) begin
                        busy <= 1;
                        done <= 0;
                        v_counter <= 0;
                        t_counter <= 0;
                        e_counter <= 0;
                        acc_bbox <= bbox_empty();
                        acc_centroid <= v3_zero();
                        acc_surface_area <= 0;
                        acc_volume <= 0;
                        acc_normal <= v3_zero();
                    end
                end

                ST_BBOX_INIT: begin
                    v_counter <= 0;
                end

                ST_BBOX_LOOP: begin
                    if (v_counter < num_vertices) begin
                        acc_bbox <= bbox_expand(acc_bbox, vertex_mem[v_counter]);
                        v_counter <= v_counter + 1;
                    end
                end

                ST_CENTROID_INIT: begin
                    v_counter <= 0;
                end

                ST_CENTROID_LOOP: begin
                    if (v_counter < num_vertices) begin
                        acc_centroid <= v3_add(acc_centroid, vertex_mem[v_counter]);
                        v_counter <= v_counter + 1;
                    end
                end

                ST_SURFACE_INIT: begin
                    t_counter <= 0;
                    acc_surface_area <= 0;
                end

                ST_SURFACE_LOOP: begin
                    if (t_counter < num_triangles) begin
                        v0_reg <= vertex_mem[triangle_mem[t_counter].v0];
                        v1_reg <= vertex_mem[triangle_mem[t_counter].v1];
                        v2_reg <= vertex_mem[triangle_mem[t_counter].v2];

                        edge1_reg <= v3_sub(vertex_mem[triangle_mem[t_counter].v1],
                                            vertex_mem[triangle_mem[t_counter].v0]);
                        edge2_reg <= v3_sub(vertex_mem[triangle_mem[t_counter].v2],
                                            vertex_mem[triangle_mem[t_counter].v0]);

                        // cross = edge1 x edge2
                        cross_reg <= v3_cross(
                            v3_sub(vertex_mem[triangle_mem[t_counter].v1], vertex_mem[triangle_mem[t_counter].v0]),
                            v3_sub(vertex_mem[triangle_mem[t_counter].v2], vertex_mem[triangle_mem[t_counter].v0])
                        );

                        // area = 0.5 * |cross|
                        acc_surface_area <= acc_surface_area +
                            fmul(v3_len(cross_reg), FIXED_HALF);

                        t_counter <= t_counter + 1;
                    end
                end

                ST_VOLUME_INIT: begin
                    t_counter <= 0;
                    acc_volume <= 0;
                end

                ST_VOLUME_LOOP: begin
                    if (t_counter < num_triangles) begin
                        vector3_t p0, p1, p2;
                        vector3_t cross_v;
                        int dot_v;
                        p0 = vertex_mem[triangle_mem[t_counter].v0];
                        p1 = vertex_mem[triangle_mem[t_counter].v1];
                        p2 = vertex_mem[triangle_mem[t_counter].v2];
                        cross_v = v3_cross(p0, p1);
                        dot_v = v3_dot(cross_v, p2);
                        acc_volume <= acc_volume + dot_v;
                        t_counter <= t_counter + 1;
                    end
                end

                ST_NORMAL_INIT: begin
                    t_counter <= 0;
                    acc_normal <= v3_zero();
                end

                ST_NORMAL_LOOP: begin
                    if (t_counter < num_triangles) begin
                        vector3_t n;
                        n = triangle_normal(
                            vertex_mem[triangle_mem[t_counter].v0],
                            vertex_mem[triangle_mem[t_counter].v1],
                            vertex_mem[triangle_mem[t_counter].v2]
                        );
                        acc_normal <= v3_add(acc_normal, n);
                        t_counter <= t_counter + 1;
                    end
                end

                ST_EDGE_INIT: begin
                    e_counter <= num_triangles * 3;  // Simplified: each triangle has 3 edges
                end

                ST_COMPACTNESS: begin
                    // compactness = (36 * pi * volume^2)^(1/3) / surface_area
                    // Simplified: compactness ~ volume^(2/3) / surface_area
                    int vol_scaled, comp_num;
                    vol_scaled = fmul(acc_volume, acc_volume);
                    comp_num = fmul(36 << FRAC_BITS, fmul(FIXED_PI, vol_scaled));
                    // Approximate cube root via lookup or iteration
                    result_compactness <= fdiv(fsqrt(comp_num), acc_surface_area);
                end

                ST_DONE: begin
                    busy <= 0;
                    done <= 1;
                    result_bbox <= acc_bbox;
                    if (num_vertices > 0)
                        result_centroid <= v3_sdiv(acc_centroid, to_fixed(num_vertices));
                    else
                        result_centroid <= v3_zero();
                    result_surface_area <= acc_surface_area;
                    result_volume <= (acc_volume < 0) ? -(acc_volume >>> 1) : (acc_volume >>> 1);  // abs / 6
                    result_avg_normal_x <= acc_normal.x;
                    result_avg_normal_y <= acc_normal.y;
                    result_avg_normal_z <= acc_normal.z;
                    result_vertex_count <= num_vertices;
                    result_triangle_count <= num_triangles;
                    result_edge_count <= e_counter;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Next state logic
    // -------------------------------------------------------------------------
    always_comb begin
        next_state = state;
        case (state)
            ST_IDLE:           if (start) next_state = ST_BBOX_INIT;
            ST_BBOX_INIT:      next_state = ST_BBOX_LOOP;
            ST_BBOX_LOOP:      if (v_counter >= num_vertices) next_state = ST_CENTROID_INIT;
            ST_CENTROID_INIT:  next_state = ST_CENTROID_LOOP;
            ST_CENTROID_LOOP:  if (v_counter >= num_vertices) next_state = ST_SURFACE_INIT;
            ST_SURFACE_INIT:   next_state = ST_SURFACE_LOOP;
            ST_SURFACE_LOOP:   if (t_counter >= num_triangles) next_state = ST_VOLUME_INIT;
            ST_VOLUME_INIT:    next_state = ST_VOLUME_LOOP;
            ST_VOLUME_LOOP:    if (t_counter >= num_triangles) next_state = ST_NORMAL_INIT;
            ST_NORMAL_INIT:    next_state = ST_NORMAL_LOOP;
            ST_NORMAL_LOOP:    if (t_counter >= num_triangles) next_state = ST_EDGE_INIT;
            ST_EDGE_INIT:      next_state = ST_COMPACTNESS;
            ST_COMPACTNESS:    next_state = ST_DONE;
            ST_DONE:           next_state = ST_IDLE;
        endcase
    end

    // -------------------------------------------------------------------------
    // Vertex memory write
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (vertex_wr_en) begin
            vertex_mem[vertex_wr_addr] <= vertex_wr_data;
        end
    end

    // -------------------------------------------------------------------------
    // Triangle memory write
    // -------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (tri_wr_en) begin
            triangle_mem[tri_wr_addr] <= tri_wr_data;
        end
    end

endmodule

`endif
