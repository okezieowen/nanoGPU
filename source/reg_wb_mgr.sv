`timescale 1ns / 1ps

module reg_wb_mgr #(
    parameter int NUM_CORES         = 2,
    parameter int NUM_WARP_SLOTS    = 4,
    parameter int WARP_SIZE         = 4,
    parameter int NUM_REGS          = 16,

    parameter int DATA_BITS     = 16,
    parameter int CORE_BITS     = $clog2(NUM_CORES),
    parameter int SLOT_BITS     = $clog2(NUM_WARP_SLOTS),
    parameter int REG_ADDR_BITS = $clog2(NUM_REGS),
    parameter int TAG_BITS      = CORE_BITS + SLOT_BITS
)(
    input logic clk,
    input logic rstn,

    // From scalar register bank
    input logic [DATA_BITS-1:0] scalar_reg_B_data,

    // From decoder
    input logic decoded_vector_alu_operation,
    input logic decoded_scalar_broadcast_operation,

    input logic decoded_scalar_alu_operation,
    input logic decoded_vector_reduce_operation,
    input logic decoded_reg_mov,
    input logic decoded_load_immediate,

    input logic [REG_ADDR_BITS-1:0] decoded_reg_write_addr,
    input logic [DATA_BITS-1:0]     decoded_immediate_value,

    // From LSU
    input logic                                 lsu_wb_valid,
    input logic                                 lsu_wb_reg_type,
    input logic [TAG_BITS-1:0]                  lsu_mem_read_tag,
    input logic [REG_ADDR_BITS-1:0]             lsu_wb_dest_reg,
    input logic [WARP_SIZE-1:0]                 lsu_wb_active_mask,
    input logic [DATA_BITS-1:0]                 lsu_scalar_data,
    input logic [WARP_SIZE-1:0] [DATA_BITS-1:0] lsu_vector_data,

    // From arithmetic and logic units
    input logic [WARP_SIZE-1:0][DATA_BITS-1:0]  vector_alu_result,
    input logic [DATA_BITS-1:0]                 scalar_alu_result,
    input logic [DATA_BITS-1:0]                 reduction_result,
    input logic [WARP_SIZE-1:0][DATA_BITS-1:0]  broadcast_data_out,

    // From scheduler and WCM
    input logic issue_valid,
    input logic wcm_admit_valid,
    input logic [WARP_SIZE-1:0] wcm_active_mask,
    input logic [SLOT_BITS-1:0] scheduled_warp_slot,

    // To WCM
    output logic                scalar_data_wb_complete,
    output logic [TAG_BITS-1:0] scalar_data_wb_tag,
    output logic                vector_data_wb_complete,
    output logic [TAG_BITS-1:0] vector_data_wb_tag,

    // To scalar register bank after arbitration
    output logic [REG_ADDR_BITS-1:0]   scalar_reg_write_addr,
    output logic [DATA_BITS-1:0]       scalar_reg_write_data,
    output logic [NUM_WARP_SLOTS-1:0]  scalar_reg_write_en_mask,
    
    // To vector register bank after arbitration
    output logic [REG_ADDR_BITS-1:0]                   vector_reg_write_addr,
    output logic [WARP_SIZE-1:0][DATA_BITS-1:0]       vector_reg_write_data,
    output logic [NUM_WARP_SLOTS-1:0][WARP_SIZE-1:0]   vector_reg_write_en_mask

);

    localparam int WB_Q_SIZE      = 4;
    localparam int WB_Q_SIZE_BITS = $clog2(WB_Q_SIZE);

    localparam logic SCALAR_REG = 1'b0;
    localparam logic VECTOR_REG = 1'b1;

    logic scalar_core_operation;
    logic vector_core_operation;

    logic enqueue_lsu_wb_scalar_data;
    logic enqueue_lsu_wb_vector_data;

    logic dequeue_wbq_scalar_data;
    logic dequeue_wbq_vector_data;

    // Memory writeback queue to avoid collision with ALU
    logic                                   wbq_reg_type    [0:WB_Q_SIZE-1];
    logic                                   wbq_empty       [0:WB_Q_SIZE-1];
    logic [WARP_SIZE-1:0][DATA_BITS-1:0]    wbq_data        [0:WB_Q_SIZE-1];
    logic [TAG_BITS-1:0]                    wbq_tag         [0:WB_Q_SIZE-1];
    logic [REG_ADDR_BITS-1:0]               wbq_reg_addr    [0:WB_Q_SIZE-1];
    logic [WARP_SIZE-1:0]                   wbq_active_mask [0:WB_Q_SIZE-1];
    logic [WB_Q_SIZE_BITS-1:0]              wbq_in_ptr;
    logic [WB_Q_SIZE_BITS-1:0]              wbq_out_ptr;

    assign scalar_core_operation = (decoded_scalar_alu_operation || decoded_vector_reduce_operation || decoded_reg_mov || decoded_load_immediate) && issue_valid;
    assign vector_core_operation = (decoded_vector_alu_operation || decoded_scalar_broadcast_operation) && issue_valid;

    assign enqueue_lsu_wb_scalar_data = lsu_wb_valid && (lsu_wb_reg_type == SCALAR_REG) && (scalar_core_operation || (!wbq_empty[wbq_out_ptr] && (wbq_reg_type[wbq_out_ptr] == SCALAR_REG)));
    assign enqueue_lsu_wb_vector_data = lsu_wb_valid && (lsu_wb_reg_type == VECTOR_REG) && (vector_core_operation || (!wbq_empty[wbq_out_ptr] && (wbq_reg_type[wbq_out_ptr] == VECTOR_REG)));    
    
    assign dequeue_wbq_scalar_data = !(scalar_core_operation) && !wbq_empty[wbq_out_ptr] && wbq_reg_type[wbq_out_ptr] == SCALAR_REG;
    assign dequeue_wbq_vector_data = !(vector_core_operation) && !wbq_empty[wbq_out_ptr] && wbq_reg_type[wbq_out_ptr] == VECTOR_REG;

    // Route mem writes to vector register file based on writeback metadata or decoded info
    always @(*) begin
        // Defaults
        vector_reg_write_data       = '0;
        vector_reg_write_addr       = '0;
        vector_reg_write_en_mask    = '0;
        vector_data_wb_complete     = '0;
        vector_data_wb_tag          = '0;

        // Write result to vector register bank
        if (vector_core_operation) begin
            vector_reg_write_en_mask[scheduled_warp_slot] = wcm_active_mask;
            vector_reg_write_addr = decoded_reg_write_addr;
            if (decoded_vector_alu_operation) begin
                vector_reg_write_data = vector_alu_result;
            end
            else begin
                vector_reg_write_data = broadcast_data_out;
            end
        end

        // Drain queue to register bank
        else if (!wbq_empty[wbq_out_ptr] && (wbq_reg_type[wbq_out_ptr] == VECTOR_REG)) begin
            vector_reg_write_data = wbq_data[wbq_out_ptr];
            vector_reg_write_addr = wbq_reg_addr[wbq_out_ptr];
            vector_reg_write_en_mask[wbq_tag[wbq_out_ptr][SLOT_BITS-1:0]] = wbq_active_mask[wbq_out_ptr];

            vector_data_wb_complete = 1'b1;
            vector_data_wb_tag = wbq_tag[wbq_out_ptr];
        end

        // Write memory return data to register bank
        else if (lsu_wb_valid && (lsu_wb_reg_type == VECTOR_REG)) begin
            vector_reg_write_data = lsu_vector_data;
            vector_reg_write_addr = lsu_wb_dest_reg;
            vector_reg_write_en_mask[lsu_mem_read_tag[SLOT_BITS-1:0]] = lsu_wb_active_mask;

            vector_data_wb_complete = 1'b1;
            vector_data_wb_tag = lsu_mem_read_tag;
        end
    end

    // Route mem writes to scalar register file based on writeback metadata or decoded info
    always @(*) begin
        // Defaults
        scalar_reg_write_data       = '0;
        scalar_reg_write_addr       = '0;
        scalar_reg_write_en_mask    = '0;
        scalar_data_wb_complete     = '0;
        scalar_data_wb_tag          = '0;      

        // Route result of scalar core operation to scalar reg
        if (scalar_core_operation) begin
            scalar_reg_write_en_mask[scheduled_warp_slot] = 1'b1;
            scalar_reg_write_addr = decoded_reg_write_addr;
            if (decoded_scalar_alu_operation) begin
                scalar_reg_write_data = scalar_alu_result;
            end
            else if (decoded_vector_reduce_operation) begin
                scalar_reg_write_data = reduction_result;
            end
            else if (decoded_reg_mov) begin
                scalar_reg_write_data = scalar_reg_B_data;
            end
            else if (decoded_load_immediate) begin
                scalar_reg_write_data = decoded_immediate_value;
            end
        end

        // Drain queue to register bank
        else if (!wbq_empty[wbq_out_ptr] && (wbq_reg_type[wbq_out_ptr] == SCALAR_REG)) begin
            scalar_reg_write_data = wbq_data[wbq_out_ptr][0];
            scalar_reg_write_addr = wbq_reg_addr[wbq_out_ptr];
            scalar_reg_write_en_mask[wbq_tag[wbq_out_ptr][SLOT_BITS-1:0]] = 1'b1;

            scalar_data_wb_complete = 1'b1;
            scalar_data_wb_tag = wbq_tag[wbq_out_ptr];
        end

        // Write memory return data to register bank
        else if (lsu_wb_valid && (lsu_wb_reg_type == SCALAR_REG)) begin
            scalar_reg_write_data = lsu_scalar_data;
            scalar_reg_write_addr = lsu_wb_dest_reg;
            scalar_reg_write_en_mask[lsu_mem_read_tag[SLOT_BITS-1:0]] = 1'b1;
            
            scalar_data_wb_complete = 1'b1;
            scalar_data_wb_tag = lsu_mem_read_tag;
        end
    end

    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            // Defaults
            wbq_in_ptr          <= '0;
            wbq_out_ptr         <= '0;
            for (int i = 0; i < WB_Q_SIZE; i++) begin
                wbq_empty[i]        <= '1;
                wbq_reg_type[i]     <= '0;
                wbq_data[i]         <= '0;
                wbq_tag[i]          <= '0;
                wbq_reg_addr[i]     <= '0;
                wbq_active_mask[i]  <= '0;
            end
        end 
        
        else begin
            // Enqueue condition 1: Memory return for vec reg + vec core op + queue has existing entry
            if (enqueue_lsu_wb_vector_data) begin
                if (wbq_empty[wbq_in_ptr]) begin
                    wbq_reg_type[wbq_in_ptr]    <= lsu_wb_reg_type;
                    wbq_data[wbq_in_ptr]        <= lsu_vector_data;
                    wbq_reg_addr[wbq_in_ptr]    <= lsu_wb_dest_reg;
                    wbq_tag[wbq_in_ptr]         <= lsu_mem_read_tag;
                    wbq_active_mask[wbq_in_ptr] <= lsu_wb_active_mask;
                    wbq_in_ptr                  <= wbq_in_ptr + 1;
                    wbq_empty[wbq_in_ptr]       <= 1'b0;
                end
            end

            // Enqueue condition 2: Memory return for scalar reg + scalar core op + queue has existing entry
            if (enqueue_lsu_wb_scalar_data) begin
                if (wbq_empty[wbq_in_ptr]) begin
                    wbq_reg_type[wbq_in_ptr]    <= lsu_wb_reg_type;
                    wbq_data[wbq_in_ptr][0]     <= lsu_scalar_data;
                    wbq_reg_addr[wbq_in_ptr]    <= lsu_wb_dest_reg;
                    wbq_tag[wbq_in_ptr]         <= lsu_mem_read_tag;
                    wbq_active_mask[wbq_in_ptr] <= lsu_wb_active_mask;
                    wbq_in_ptr                  <= wbq_in_ptr + 1;
                    wbq_empty[wbq_in_ptr]       <= 1'b0;
                end
            end

            // Dequeue condition 1: No scalar core op + queue head has scalar data
            if (dequeue_wbq_scalar_data) begin
                wbq_out_ptr <= wbq_out_ptr + 1;
                wbq_empty[wbq_out_ptr] <= 1'b1;
            end

            // Dequeue condition 2: No vector core op + queue head has scalar data            
            if (dequeue_wbq_vector_data) begin
                wbq_out_ptr <= wbq_out_ptr + 1;
                wbq_empty[wbq_out_ptr] <= 1'b1;
            end
        end
    end
endmodule