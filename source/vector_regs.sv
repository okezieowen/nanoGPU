`timescale 1ns/1ps

module vector_reg_bank #(
    parameter int NUM_WARP_SLOTS = 4,
    parameter int WARP_SIZE      = 4,
    parameter int NUM_REGS       = 16,

    parameter int MAX_BLOCKS = 4,
    parameter int MAX_BLOCKS_SIZE = 16,

    parameter int DATA_BITS      = 16,
    parameter int REG_ADDR_BITS  = $clog2(NUM_REGS),
    parameter int SLOT_BITS      = $clog2(NUM_WARP_SLOTS),

    parameter int BLOCK_ID_BITS = $clog2(MAX_BLOCKS + 1),
    parameter int BLOCK_SIZE_BITS = $clog2(MAX_BLOCKS_SIZE + 1)
)(
    input logic clk,
    input logic rstn,

    // From admitter
    input logic admit_valid,
    input logic [SLOT_BITS-1:0] admit_slot,
    input logic [BLOCK_ID_BITS-1:0] admit_block_id,
    input logic [BLOCK_SIZE_BITS-1:0] admit_block_dim,

    // From scheduler
    input logic [SLOT_BITS-1:0] scheduled_warp_slot,    

    // Clocked write ports
    input logic [NUM_WARP_SLOTS-1:0][WARP_SIZE-1:0] vector_write_en_mask,
    input logic [REG_ADDR_BITS-1:0] vector_reg_write_addr,
    input logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_write_data,

    // Asynchronous read ports
    input logic [REG_ADDR_BITS-1:0] decoded_reg_A_addr,
    input logic [REG_ADDR_BITS-1:0] decoded_reg_B_addr,

    output logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_reg_A_data,
    output logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_reg_B_data
);

    localparam int THREAD_ID_REG = 13;
    localparam int BLOCK_ID_REG  = 14;
    localparam int BLOCK_DIM_REG = 15;


    // Register bank
    logic [DATA_BITS-1:0] reg_bank [0:NUM_WARP_SLOTS-1][0:WARP_SIZE-1][0:NUM_REGS-1];
    logic [(NUM_WARP_SLOTS * WARP_SIZE)-1:0] vector_write_en_mask_flattened;
    logic [WARP_SIZE-1:0] temp;

    always @(*) begin
        for (int i = 0; i < NUM_WARP_SLOTS; i++) begin
                temp = vector_write_en_mask[i];
            for (int j = 0; j < WARP_SIZE; j++) begin
                vector_write_en_mask_flattened[(i*WARP_SIZE) + j] = temp[j]; // Workaround since Icarus has a limitation where only the last dimension is allowed to remain unknown at elaboration time
            end
        end
    end

    // Clocked register writes
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
                for (int l = 0; l < WARP_SIZE; l++) begin
                    for (int r = 0; r < NUM_REGS; r++) begin
                        reg_bank[s][l][r] <= '0;
                    end
                end
            end
        end 
        else begin
            for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
                // Initialize the admitted warp slot on an admit event
                if (admit_valid && (s == admit_slot)) begin
                    for (int l = 0; l < WARP_SIZE; l++) begin
                        for (int r = 0; r < NUM_REGS; r++) begin
                            case (r)
                                BLOCK_ID_REG: reg_bank[s][l][r] <= DATA_BITS'(admit_block_id << 8); // Convert to Q8.8 int, pad then store
                                BLOCK_DIM_REG: reg_bank[s][l][r] <= DATA_BITS'(admit_block_dim << 8); // Convert to Q8.8 int, pad then store
                                THREAD_ID_REG: reg_bank[s][l][r] <= DATA_BITS'(l << 8); // Convert to Q8.8 int, pad then store 
                                default: reg_bank[s][l][r] <= '0;
                            endcase
                        end
                    end
                end 
                else begin
                    // Normal register write
                    for (int l = 0; l < WARP_SIZE; l++) begin
                        if (
                            vector_write_en_mask_flattened[(s * WARP_SIZE) + l] &&  // Workaround since Icarus has a limitation where only the last dimension is allowed to remain unknown at elaboration time
                            vector_reg_write_addr != BLOCK_ID_REG && 
                            vector_reg_write_addr != BLOCK_DIM_REG && 
                            vector_reg_write_addr != THREAD_ID_REG
                            ) begin
                            reg_bank[s][l][vector_reg_write_addr] <= vector_write_data[l];
                        end
                    end
                end
            end
        end
    end

    // Asynchronous reads
    always @(*) begin
        for (int l = 0; l < WARP_SIZE; l++) begin
            vector_reg_A_data[l] = reg_bank[scheduled_warp_slot][l][decoded_reg_A_addr];
            vector_reg_B_data[l] = reg_bank[scheduled_warp_slot][l][decoded_reg_B_addr];
        end
    end
endmodule