`timescale 1ns/1ps

module scalar_reg_bank #(
    parameter int NUM_WARP_SLOTS = 4,
    parameter int NUM_REGS       = 16,
    parameter int DATA_BITS      = 16,
    parameter int REG_ADDR_BITS  = $clog2(NUM_REGS),
    parameter int SLOT_BITS      = $clog2(NUM_WARP_SLOTS),
    parameter int MAX_BLOCKS = 4,
    parameter int MAX_BLOCKS_SIZE = 16,
    parameter int BLOCK_ID_BITS = $clog2(MAX_BLOCKS + 1),
    parameter int BLOCK_SIZE_BITS = $clog2(MAX_BLOCKS_SIZE + 1)
)(
    input logic clk,
    input logic rstn,

    // Dispatcher
    input logic admit_valid,
    input logic [SLOT_BITS-1:0] admit_slot,
    input logic [BLOCK_ID_BITS-1:0] admit_block_id,
    input logic [BLOCK_SIZE_BITS-1:0] admit_block_dim,

    // From warp scheduler
    input logic [SLOT_BITS-1:0] scheduled_warp_slot,

    // From writeback arbitrator
    input logic [NUM_WARP_SLOTS-1:0] scalar_write_en_mask,
    input logic [REG_ADDR_BITS-1:0] scalar_reg_write_addr,
    input logic [DATA_BITS-1:0] scalar_write_data,

    // From decoder
    input logic [REG_ADDR_BITS-1:0] decoded_reg_A_addr,
    input logic [REG_ADDR_BITS-1:0] decoded_reg_B_addr,

    // Read data for scheduled warp
    output logic [DATA_BITS-1:0] scalar_reg_A_data,
    output logic [DATA_BITS-1:0] scalar_reg_B_data
);

    localparam int BLOCK_ID_REG  = 14;
    localparam int BLOCK_DIM_REG = 15;

    logic [DATA_BITS-1:0] reg_bank [0:NUM_WARP_SLOTS-1][0:NUM_REGS-1];

    // Synchronous writes
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
                for (int r = 0; r < NUM_REGS; r++) begin
                    reg_bank[s][r] <= '0;
                end
            end
        end
        else begin
            for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
                if (admit_valid && (admit_slot == s)) begin
                    for (int r = 0; r < NUM_REGS; r++) begin
                        case (r)
                            BLOCK_ID_REG: reg_bank[s][r] <= DATA_BITS'(admit_block_id << 8); // Convert to Q8.8 int, pad then store
                            BLOCK_DIM_REG: reg_bank[s][r] <= DATA_BITS'(admit_block_dim << 8); // Convert to Q8.8 int, pad then store
                            default: reg_bank[s][r] <= '0;
                        endcase
                    end
                end
                else if (
                    scalar_write_en_mask[s] &&
                    scalar_reg_write_addr != BLOCK_ID_REG &&
                    scalar_reg_write_addr != BLOCK_DIM_REG
                    ) begin
                    reg_bank[s][scalar_reg_write_addr] <= scalar_write_data;
                end
            end
        end
    end

    // Asynchronous reads from scheduled warp
    always @(*) begin
        scalar_reg_A_data = reg_bank[scheduled_warp_slot][decoded_reg_A_addr];
        scalar_reg_B_data = reg_bank[scheduled_warp_slot][decoded_reg_B_addr];
    end
endmodule