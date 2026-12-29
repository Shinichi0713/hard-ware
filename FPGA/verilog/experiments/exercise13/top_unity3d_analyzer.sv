// ============================================================================
// Unity 3D Analyzer - Top-Level Integration Module
// SystemVerilog RTL for Hardware-Accelerated 3D Mesh Analysis
// Fixed-Point Q16.16, AXI-Lite Control Interface
// ============================================================================
`ifndef TOP_UNITY3D_ANALYZER_SV
`define TOP_UNITY3D_ANALYZER_SV

`include "fixed_point_math.sv"
`include "vector3_ops.sv"
`include "bounding_box.sv"
`include "triangle_ops.sv"
`include "mesh_analyzer_engine.sv"
`include "bvh_engine.sv"
`include "octree_engine.sv"
`include "raycast_engine.sv"

module top_unity3d_analyzer #(
    parameter int MAX_VERTICES  = 1024,
    parameter int MAX_TRIANGLES = 2048,
    parameter int MAX_POINTS    = 1024,
    parameter int MAX_BVH_NODES = 4096,
    parameter int DATA_WIDTH    = 32,
    parameter int ADDR_WIDTH    = 16
)(
    input  logic                    clk,
    input  logic                    rst_n,

    // ========================================================================
    // AXI-Lite Control Interface
    // ========================================================================
    // Write Address Channel
    input  logic [ADDR_WIDTH-1:0]   s_axi_awaddr,
    input  logic                    s_axi_awvalid,
    output logic                    s_axi_awready,

    // Write Data Channel
    input  logic [DATA_WIDTH-1:0]   s_axi_wdata,
    input  logic [3:0]              s_axi_wstrb,
    input  logic                    s_axi_wvalid,
    output logic                    s_axi_wready,

    // Write Response Channel
    output logic [1:0]              s_axi_bresp,
    output logic                    s_axi_bvalid,
    input  logic                    s_axi_bready,

    // Read Address Channel
    input  logic [ADDR_WIDTH-1:0]   s_axi_araddr,
    input  logic                    s_axi_arvalid,
    output logic                    s_axi_arready,

    // Read Data Channel
    output logic [DATA_WIDTH-1:0]   s_axi_rdata,
    output logic [1:0]              s_axi_rresp,
    output logic                    s_axi_rvalid,
    input  logic                    s_axi_rready,

    // ========================================================================
    // Interrupt
    // ========================================================================
    output logic                    irq_analysis_done,
    output logic                    irq_raycast_hit,
    output logic                    irq_bvh_build_done,
    output logic                    irq_octree_build_done
);

    import fixed_point_math::*;
    import vector3_ops::*;
    import bounding_box::*;
    import triangle_ops::*;

    // ========================================================================
    // Register Map (AXI-Lite)
    // ========================================================================
    // 0x00: Control Register
    //   [0]: start_mesh_analysis
    //   [1]: start_bvh_build
    //   [2]: start_octree_build
    //   [3]: start_raycast
    //   [4]: reset_all
    // 0x04: Status Register
    //   [0]: mesh_busy
    //   [1]: mesh_done
    //   [2]: bvh_busy
    //   [3]: bvh_done
    //   [4]: octree_busy
    //   [5]: octree_done
    //   [6]: raycast_busy
    //   [7]: raycast_done
    // 0x08: Num Vertices
    // 0x0C: Num Triangles
    // 0x10: Num Points (Octree)
    // 0x14: Ray Origin X
    // 0x18: Ray Origin Y
    // 0x1C: Ray Origin Z
    // 0x20: Ray Direction X
    // 0x24: Ray Direction Y
    // 0x28: Ray Direction Z
    // 0x2C: Ray Max Distance
    // 0x30: Result Bounding Box Min X
    // 0x34: Result Bounding Box Min Y
    // 0x38: Result Bounding Box Min Z
    // 0x3C: Result Bounding Box Max X
    // 0x40: Result Bounding Box Max Y
    // 0x44: Result Bounding Box Max Z
    // 0x48: Result Surface Area
    // 0x4C: Result Volume
    // 0x50: Result Vertex Count
    // 0x54: Result Triangle Count
    // 0x58: Result Compactness
    // 0x5C: Raycast Hit
    // 0x60: Raycast T (distance)
    // 0x64: Raycast Triangle ID
    // 0x68: BVH Node Count
    // 0x6C: BVH Leaf Count
    // 0x70: BVH Max Depth
    // 0x74: Octree Node Count
    // 0x78: Octree Leaf Count
    // 0x7C: Octree Max Depth
    // 0x80-0xFF: Reserved

    // ========================================================================
    // Control/Status Registers
    // ========================================================================
    logic [31:0] ctrl_reg;
    logic [31:0] status_reg;
    logic [31:0] num_vertices_reg;
    logic [31:0] num_triangles_reg;
    logic [31:0] num_points_reg;

    // Ray registers
    vector3_t    ray_origin_reg;
    vector3_t    ray_direction_reg;
    int          ray_max_t_reg;

    // Result registers
    bbox_t       result_bbox_reg;
    int          result_surface_area_reg;
    int          result_volume_reg;
    int          result_vertex_count_reg;
    int          result_triangle_count_reg;
    int          result_compactness_reg;
    logic        result_ray_hit_reg;
    int          result_ray_t_reg;
    int          result_ray_tri_id_reg;
    int          result_bvh_nodes_reg;
    int          result_bvh_leaves_reg;
    int          result_bvh_depth_reg;
    int          result_octree_nodes_reg;
    int          result_octree_leaves_reg;
    int          result_octree_depth_reg;

    // ========================================================================
    // AXI-Lite Write FSM
    // ========================================================================
    typedef enum logic [2:0] {
        WR_IDLE,
        WR_ADDR,
        WR_DATA,
        WR_RESP
    } wr_state_t;

    wr_state_t wr_state;
    logic [ADDR_WIDTH-1:0] wr_addr;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_state <= WR_IDLE;
            s_axi_awready <= 0;
            s_axi_wready  <= 0;
            s_axi_bvalid  <= 0;
            s_axi_bresp   <= 0;
            ctrl_reg <= 0;
            num_vertices_reg <= 0;
            num_triangles_reg <= 0;
            num_points_reg <= 0;
            ray_origin_reg <= '{0, 0, 0};
            ray_direction_reg <= '{FIXED_ONE, 0, 0};
            ray_max_t_reg <= 32'h7FFFFFFF;
            wr_addr <= 0;
        end else begin
            case (wr_state)
                WR_IDLE: begin
                    s_axi_awready <= 1;
                    if (s_axi_awvalid) begin
                        wr_addr <= s_axi_awaddr;
                        wr_state <= WR_ADDR;
                    end
                end

                WR_ADDR: begin
                    s_axi_awready <= 0;
                    s_axi_wready <= 1;
                    wr_state <= WR_DATA;
                end

                WR_DATA: begin
                    if (s_axi_wvalid) begin
                        case (wr_addr[7:0])
                            8'h00: ctrl_reg <= s_axi_wdata;
                            8'h08: num_vertices_reg <= s_axi_wdata;
                            8'h0C: num_triangles_reg <= s_axi_wdata;
                            8'h10: num_points_reg <= s_axi_wdata;
                            8'h14: ray_origin_reg.x <= int'(s_axi_wdata);
                            8'h18: ray_origin_reg.y <= int'(s_axi_wdata);
                            8'h1C: ray_origin_reg.z <= int'(s_axi_wdata);
                            8'h20: ray_direction_reg.x <= int'(s_axi_wdata);
                            8'h24: ray_direction_reg.y <= int'(s_axi_wdata);
                            8'h28: ray_direction_reg.z <= int'(s_axi_wdata);
                            8'h2C: ray_max_t_reg <= int'(s_axi_wdata);
                        endcase
                        s_axi_wready <= 0;
                        s_axi_bvalid <= 1;
                        s_axi_bresp  <= 2'b00;  // OKAY
                        wr_state <= WR_RESP;
                    end
                end

                WR_RESP: begin
                    if (s_axi_bready) begin
                        s_axi_bvalid <= 0;
                        wr_state <= WR_IDLE;
                    end
                end
            endcase
        end
    end

    // ========================================================================
    // AXI-Lite Read FSM
    // ========================================================================
    typedef enum logic [2:0] {
        RD_IDLE,
        RD_DATA
    } rd_state_t;

    rd_state_t rd_state;
    logic [ADDR_WIDTH-1:0] rd_addr;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_state <= RD_IDLE;
            s_axi_arready <= 0;
            s_axi_rvalid  <= 0;
            s_axi_rresp   <= 0;
            s_axi_rdata   <= 0;
            rd_addr <= 0;
        end else begin
            case (rd_state)
                RD_IDLE: begin
                    s_axi_arready <= 1;
                    if (s_axi_arvalid) begin
                        rd_addr <= s_axi_araddr;
                        s_axi_arready <= 0;
                        rd_state <= RD_DATA;
                    end
                end

                RD_DATA: begin
                    s_axi_rvalid <= 1;
                    s_axi_rresp  <= 2'b00;
                    case (rd_addr[7:0])
                        8'h00: s_axi_rdata <= ctrl_reg;
                        8'h04: s_axi_rdata <= status_reg;
                        8'h08: s_axi_rdata <= num_vertices_reg;
                        8'h0C: s_axi_rdata <= num_triangles_reg;
                        8'h10: s_axi_rdata <= num_points_reg;
                        8'h14: s_axi_rdata <= unsigned'(ray_origin_reg.x);
                        8'h18: s_axi_rdata <= unsigned'(ray_origin_reg.y);
                        8'h1C: s_axi_rdata <= unsigned'(ray_origin_reg.z);
                        8'h20: s_axi_rdata <= unsigned'(ray_direction_reg.x);
                        8'h24: s_axi_rdata <= unsigned'(ray_direction_reg.y);
                        8'h28: s_axi_rdata <= unsigned'(ray_direction_reg.z);
                        8'h2C: s_axi_rdata <= unsigned'(ray_max_t_reg);
                        8'h30: s_axi_rdata <= unsigned'(result_bbox_reg.min_p.x);
                        8'h34: s_axi_rdata <= unsigned'(result_bbox_reg.min_p.y);
                        8'h38: s_axi_rdata <= unsigned'(result_bbox_reg.min_p.z);
                        8'h3C: s_axi_rdata <= unsigned'(result_bbox_reg.max_p.x);
                        8'h40: s_axi_rdata <= unsigned'(result_bbox_reg.max_p.y);
                        8'h44: s_axi_rdata <= unsigned'(result_bbox_reg.max_p.z);
                        8'h48: s_axi_rdata <= unsigned'(result_surface_area_reg);
                        8'h4C: s_axi_rdata <= unsigned'(result_volume_reg);
                        8'h50: s_axi_rdata <= unsigned'(result_vertex_count_reg);
                        8'h54: s_axi_rdata <= unsigned'(result_triangle_count_reg);
                        8'h58: s_axi_rdata <= unsigned'(result_compactness_reg);
                        8'h5C: s_axi_rdata <= {31'd0, result_ray_hit_reg};
                        8'h60: s_axi_rdata <= unsigned'(result_ray_t_reg);
                        8'h64: s_axi_rdata <= unsigned'(result_ray_tri_id_reg);
                        8'h68: s_axi_rdata <= unsigned'(result_bvh_nodes_reg);
                        8'h6C: s_axi_rdata <= unsigned'(result_bvh_leaves_reg);
                        8'h70: s_axi_rdata <= unsigned'(result_bvh_depth_reg);
                        8'h74: s_axi_rdata <= unsigned'(result_octree_nodes_reg);
                        8'h78: s_axi_rdata <= unsigned'(result_octree_leaves_reg);
                        8'h7C: s_axi_rdata <= unsigned'(result_octree_depth_reg);
                        default: s_axi_rdata <= 32'hDEADBEEF;
                    endcase
                    rd_state <= RD_IDLE;
                end
            endcase

            if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 0;
            end
        end
    end

    // ========================================================================
    // Control Signal Generation
    // ========================================================================
    logic mesh_start_pulse;
    logic bvh_build_pulse;
    logic octree_build_pulse;
    logic raycast_start_pulse;
    logic global_reset;

    // Edge detection for start pulses
    logic ctrl_reg_d;
    always_ff @(posedge clk) ctrl_reg_d <= ctrl_reg[0];

    assign mesh_start_pulse     = ctrl_reg[0] && !ctrl_reg_d;
    assign bvh_build_pulse      = ctrl_reg[1];
    assign octree_build_pulse   = ctrl_reg[2];
    assign raycast_start_pulse  = ctrl_reg[3];
    assign global_reset         = ctrl_reg[4];

    // ========================================================================
    // Mesh Analyzer Engine Instance
    // ========================================================================
    logic                    mesh_busy;
    logic                    mesh_done;
    logic                    mesh_vertex_wr_en;
    logic [$clog2(MAX_VERTICES)-1:0] mesh_vertex_wr_addr;
    vector3_t                mesh_vertex_wr_data;
    logic                    mesh_tri_wr_en;
    logic [$clog2(MAX_TRIANGLES)-1:0] mesh_tri_wr_addr;
    triangle_t               mesh_tri_wr_data;

    bbox_t                   mesh_result_bbox;
    vector3_t                mesh_result_centroid;
    int                      mesh_result_surface_area;
    int                      mesh_result_volume;
    int                      mesh_result_compactness;
    int                      mesh_result_avg_normal_x;
    int                      mesh_result_avg_normal_y;
    int                      mesh_result_avg_normal_z;
    int                      mesh_result_vertex_count;
    int                      mesh_result_triangle_count;
    int                      mesh_result_edge_count;

    mesh_analyzer_engine #(
        .MAX_VERTICES(MAX_VERTICES),
        .MAX_TRIANGLES(MAX_TRIANGLES)
    ) u_mesh_analyzer (
        .clk             (clk),
        .rst_n           (rst_n && !global_reset),
        .start           (mesh_start_pulse),
        .busy            (mesh_busy),
        .done            (mesh_done),
        .vertex_wr_en    (mesh_vertex_wr_en),
        .vertex_wr_addr  (mesh_vertex_wr_addr),
        .vertex_wr_data  (mesh_vertex_wr_data),
        .tri_wr_en       (mesh_tri_wr_en),
        .tri_wr_addr     (mesh_tri_wr_addr),
        .tri_wr_data     (mesh_tri_wr_data),
        .num_vertices    (num_vertices_reg[$clog2(MAX_VERTICES):0]),
        .num_triangles   (num_triangles_reg[$clog2(MAX_TRIANGLES):0]),
        .result_bbox     (mesh_result_bbox),
        .result_centroid (mesh_result_centroid),
        .result_surface_area(mesh_result_surface_area),
        .result_volume   (mesh_result_volume),
        .result_compactness(mesh_result_compactness),
        .result_avg_normal_x(mesh_result_avg_normal_x),
        .result_avg_normal_y(mesh_result_avg_normal_y),
        .result_avg_normal_z(mesh_result_avg_normal_z),
        .result_vertex_count(mesh_result_vertex_count),
        .result_triangle_count(mesh_result_triangle_count),
        .result_edge_count(mesh_result_edge_count)
    );

    // ========================================================================
    // BVH Engine Instance
    // ========================================================================
    logic                    bvh_build_busy;
    logic                    bvh_build_done;
    logic                    bvh_tri_wr_en;
    logic [$clog2(MAX_TRIANGLES)-1:0] bvh_tri_wr_addr;
    vector3_t                bvh_tri_v0_wr;
    vector3_t                bvh_tri_v1_wr;
    vector3_t                bvh_tri_v2_wr;
    logic                    bvh_ray_valid;
    ray_t                    bvh_ray_in;
    logic                    bvh_ray_hit;
    int                      bvh_ray_t;
    int                      bvh_ray_tri_id;
    logic                    bvh_ray_done;
    logic [$clog2(MAX_BVH_NODES):0] bvh_node_count;
    logic [$clog2(MAX_BVH_NODES):0] bvh_leaf_count;
    logic [7:0]              bvh_max_depth;

    bvh_engine #(
        .MAX_TRIANGLES(MAX_TRIANGLES),
        .MAX_NODES(MAX_BVH_NODES)
    ) u_bvh_engine (
        .clk             (clk),
        .rst_n           (rst_n && !global_reset),
        .build_start     (bvh_build_pulse),
        .build_busy      (bvh_build_busy),
        .build_done      (bvh_build_done),
        .tri_wr_en       (bvh_tri_wr_en),
        .tri_wr_addr     (bvh_tri_wr_addr),
        .tri_v0          (bvh_tri_v0_wr),
        .tri_v1          (bvh_tri_v1_wr),
        .tri_v2          (bvh_tri_v2_wr),
        .num_triangles   (num_triangles_reg[$clog2(MAX_TRIANGLES):0]),
        .ray_valid       (bvh_ray_valid),
        .ray_in          (bvh_ray_in),
        .ray_hit         (bvh_ray_hit),
        .ray_t           (bvh_ray_t),
        .ray_tri_id      (bvh_ray_tri_id),
        .ray_done        (bvh_ray_done),
        .node_count      (bvh_node_count),
        .leaf_count      (bvh_leaf_count),
        .max_depth       (bvh_max_depth)
    );

    // ========================================================================
    // Octree Engine Instance
    // ========================================================================
    logic                    octree_build_busy;
    logic                    octree_build_done;
    logic                    octree_point_wr_en;
    logic [$clog2(MAX_POINTS)-1:0] octree_point_wr_addr;
    vector3_t                octree_point_wr_data;
    logic                    octree_nn_valid;
    vector3_t                octree_nn_query;
    logic                    octree_nn_done;
    vector3_t                octree_nn_result;
    int                      octree_nn_dist_sq;
    logic [$clog2(MAX_POINTS)-1:0] octree_nn_idx;
    logic                    octree_range_valid;
    vector3_t                octree_range_query;
    int                      octree_range_radius_sq;
    logic                    octree_range_done;
    logic [$clog2(MAX_POINTS):0] octree_range_count;
    logic [$clog2(MAX_POINTS):0] octree_node_count;
    logic [$clog2(MAX_POINTS):0] octree_leaf_count;
    logic [7:0]              octree_max_depth;

    octree_engine #(
        .MAX_POINTS(MAX_POINTS),
        .MAX_NODES(MAX_BVH_NODES)
    ) u_octree_engine (
        .clk                 (clk),
        .rst_n               (rst_n && !global_reset),
        .build_start         (octree_build_pulse),
        .build_busy          (octree_build_busy),
        .build_done          (octree_build_done),
        .point_wr_en         (octree_point_wr_en),
        .point_wr_addr       (octree_point_wr_addr),
        .point_wr_data       (octree_point_wr_data),
        .num_points          (num_points_reg[$clog2(MAX_POINTS):0]),
        .nn_query_valid      (octree_nn_valid),
        .nn_query_point      (octree_nn_query),
        .nn_done             (octree_nn_done),
        .nn_result_point     (octree_nn_result),
        .nn_result_dist_sq   (octree_nn_dist_sq),
        .nn_result_idx       (octree_nn_idx),
        .range_query_valid   (octree_range_valid),
        .range_query_point   (octree_range_query),
        .range_query_radius_sq(octree_range_radius_sq),
        .range_done          (octree_range_done),
        .range_result_count  (octree_range_count),
        .range_result_indices(),
        .octree_node_count   (octree_node_count),
        .octree_leaf_count   (octree_leaf_count),
        .octree_max_depth    (octree_max_depth)
    );

    // ========================================================================
    // Raycast Engine Instance
    // ========================================================================
    logic                    raycast_busy;
    logic                    raycast_done;
    logic                    raycast_hit;
    int                      raycast_t;
    int                      raycast_tri_id;
    vector3_t                raycast_hit_point;
    int                      raycast_hit_count;

    raycast_engine #(
        .MAX_TRIANGLES(MAX_TRIANGLES)
    ) u_raycast_engine (
        .clk             (clk),
        .rst_n           (rst_n && !global_reset),
        .tri_wr_en       (1'b0),
        .tri_wr_addr     ('0),
        .tri_v0_wr       ('0),
        .tri_v1_wr       ('0),
        .tri_v2_wr       ('0),
        .ray_valid       (raycast_start_pulse),
        .ray_in          ('{ray_origin_reg, ray_direction_reg}),
        .ray_max_t       (ray_max_t_reg),
        .ray_hit         (raycast_hit),
        .ray_t_out       (raycast_t),
        .ray_tri_id_out  (raycast_tri_id),
        .ray_hit_point   (raycast_hit_point),
        .ray_done        (raycast_done),
        .num_triangles   (num_triangles_reg[$clog2(MAX_TRIANGLES):0]),
        .start_batch     (raycast_start_pulse),
        .batch_busy      (raycast_busy),
        .batch_done      (raycast_done),
        .batch_hit_count (raycast_hit_count)
    );

    // ========================================================================
    // Result Capture
    // ========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result_bbox_reg <= bbox_empty();
            result_surface_area_reg <= 0;
            result_volume_reg <= 0;
            result_vertex_count_reg <= 0;
            result_triangle_count_reg <= 0;
            result_compactness_reg <= 0;
            result_ray_hit_reg <= 0;
            result_ray_t_reg <= 0;
            result_ray_tri_id_reg <= -1;
            result_bvh_nodes_reg <= 0;
            result_bvh_leaves_reg <= 0;
            result_bvh_depth_reg <= 0;
            result_octree_nodes_reg <= 0;
            result_octree_leaves_reg <= 0;
            result_octree_depth_reg <= 0;
        end else begin
            if (mesh_done) begin
                result_bbox_reg <= mesh_result_bbox;
                result_surface_area_reg <= mesh_result_surface_area;
                result_volume_reg <= mesh_result_volume;
                result_vertex_count_reg <= mesh_result_vertex_count;
                result_triangle_count_reg <= mesh_result_triangle_count;
                result_compactness_reg <= mesh_result_compactness;
            end

            if (bvh_build_done) begin
                result_bvh_nodes_reg <= int'(bvh_node_count);
                result_bvh_leaves_reg <= int'(bvh_leaf_count);
                result_bvh_depth_reg <= int'(bvh_max_depth);
            end

            if (octree_build_done) begin
                result_octree_nodes_reg <= int'(octree_node_count);
                result_octree_leaves_reg <= int'(octree_leaf_count);
                result_octree_depth_reg <= int'(octree_max_depth);
            end

            if (raycast_done) begin
                result_ray_hit_reg <= raycast_hit;
                result_ray_t_reg <= raycast_t;
                result_ray_tri_id_reg <= raycast_tri_id;
            end
        end
    end

    // ========================================================================
    // Status Register Assembly
    // ========================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            status_reg <= 0;
        end else begin
            status_reg[0]  <= mesh_busy;
            status_reg[1]  <= mesh_done;
            status_reg[2]  <= bvh_build_busy;
            status_reg[3]  <= bvh_build_done;
            status_reg[4]  <= octree_build_busy;
            status_reg[5]  <= octree_build_done;
            status_reg[6]  <= raycast_busy;
            status_reg[7]  <= raycast_done;
            status_reg[31:8] <= 0;
        end
    end

    // ========================================================================
    // Interrupt Generation
    // ========================================================================
    logic mesh_done_d, bvh_done_d, octree_done_d;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mesh_done_d <= 0;
            bvh_done_d <= 0;
            octree_done_d <= 0;
            irq_analysis_done <= 0;
            irq_raycast_hit <= 0;
            irq_bvh_build_done <= 0;
            irq_octree_build_done <= 0;
        end else begin
            mesh_done_d <= mesh_done;
            bvh_done_d <= bvh_build_done;
            octree_done_d <= octree_build_done;

            irq_analysis_done <= mesh_done && !mesh_done_d;
            irq_bvh_build_done <= bvh_build_done && !bvh_done_d;
            irq_octree_build_done <= octree_build_done && !octree_done_d;
            irq_raycast_hit <= raycast_hit;
        end
    end

    // ========================================================================
    // Auto-clear control register after start
    // ========================================================================
    always_ff @(posedge clk) begin
        if (mesh_start_pulse || bvh_build_pulse || octree_build_pulse || raycast_start_pulse)
            ctrl_reg[3:0] <= 4'b0000;
    end

endmodule

`endif
