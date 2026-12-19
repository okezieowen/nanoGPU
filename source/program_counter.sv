`timescale 1ns / 1ps

module nzp #(
    parameter int DATA_BITS = 16
)(
    input logic clk,
    input logic rstn,

    // From warp admission
    input logic admit_valid,

    // From decoder
    input logic [2:0] nzp_cmp_value,
    input logic nzp_reg_write_en,

    // Result of current instruction
    input logic signed [DATA_BITS-1:0] nzp_data_in,

    // To program counter
    output logic branch_enabled
);

    logic [2:0] nzp_result;
    logic [2:0] nzp_reg_data;

    // ALU result sign determination logic
    always @(*) begin
        if (nzp_data_in < 0) begin
            nzp_result = 3'b100;
        end
        else if (nzp_data_in == 0) begin
            nzp_result = 3'b010;
        end
        else begin
            nzp_result = 3'b001;
        end
    end

    // Branch if condition is met
    always @(*) begin
        if (|(nzp_cmp_value & nzp_reg_data)) begin
            branch_enabled = 1'b1;
        end
        else begin
            branch_enabled = 1'b0;
        end
    end

    // NZP register logic
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            nzp_reg_data <= '0;
        end
        else if (admit_valid) begin
            nzp_reg_data <= '0;            
        end
        else if (nzp_reg_write_en) begin
            nzp_reg_data <= nzp_result;
        end
    end
endmodule

// Program counter
module pc #(
    parameter int INSTR_MEM_DEPTH = 64,
    parameter int INSTR_MEM_ADDR_BITS = $clog2(INSTR_MEM_DEPTH)
)(
    input logic clk,
    input logic rstn,

    // From decoder
    input logic branch_instruction,
    input logic [INSTR_MEM_ADDR_BITS-1:0] imm_addr,

    // Derived from decoder
    input logic pc_en,

    // From admitter
    input logic admit_valid,

    // From NZP module
    input logic nzp_branch_enabled,

    // Output
    output logic [INSTR_MEM_ADDR_BITS-1:0] pc_out
);

    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            pc_out <= '0;
        end
        else if (admit_valid) begin
            pc_out <= '0;        // Entry address of kernel
        end
        else if (pc_en) begin
            if (branch_instruction) begin // We could potentially branch
                if (nzp_branch_enabled)     // Oh we branching branching
                    pc_out <= imm_addr;
                else
                    pc_out <= pc_out + 1'b1;       
            end
            else begin
                pc_out <= pc_out + 1'b1;
            end
        end
    end
endmodule

// Program counter bank for SM
module pc_bank #(
    parameter int DATA_BITS = 16,
    parameter int NUM_WARP_SLOTS = 4,
    parameter int SLOT_BITS = $clog2(NUM_WARP_SLOTS),
    parameter int INSTR_MEM_DEPTH = 64,
    parameter int INSTR_MEM_ADDR_BITS = $clog2(INSTR_MEM_DEPTH)
)(
    input logic clk,
    input logic rstn,

    // From decoder
    input logic halt,
    input logic decoded_branch_instruction,
    input logic decoded_nzp_reg_write_en,
    input logic [2:0] decoded_nzp_cmp_value,
    input logic [INSTR_MEM_ADDR_BITS-1:0] decoded_immediate_address,

    // From execution unit
    input logic [DATA_BITS-1:0] execution_result,

    // From warp admitter
    input  logic admit_valid,
    input  logic [SLOT_BITS-1:0] admit_slot,

    // From warp scheduler
    input  logic issue_valid,
    input  logic [SLOT_BITS-1:0] scheduled_warp_slot,

    // To instruction cache
    output logic [NUM_WARP_SLOTS-1:0][INSTR_MEM_ADDR_BITS-1:0] pc_out
);

    logic [NUM_WARP_SLOTS-1:0] admit_valid_dist;
    logic [NUM_WARP_SLOTS-1:0] pc_en_dist;
    logic [NUM_WARP_SLOTS-1:0] branch_instruction_dist;
    logic [NUM_WARP_SLOTS-1:0] nzp_reg_write_en_dist;
    logic [NUM_WARP_SLOTS-1:0][2:0] nzp_cmp_value_dist;
    logic [NUM_WARP_SLOTS-1:0] branch_enabled_dist;

    always @(*) begin
        admit_valid_dist = '0;
        pc_en_dist = '0;
        branch_instruction_dist = '0;
        nzp_cmp_value_dist = '0;
        nzp_reg_write_en_dist = '0;

        // Initialize PC when a new warp is admitted
        if (admit_valid)
            admit_valid_dist[admit_slot] = 1'b1;
        
        // Valid instruction was issued
        if (issue_valid) begin
            // Store NZP value
            nzp_reg_write_en_dist[scheduled_warp_slot] = decoded_nzp_reg_write_en;
            
            // We have not gotten to the end of the kernel
            if (!halt) begin
                pc_en_dist[scheduled_warp_slot] = 1'b1;
            end

            // We are at a branching instruction
            if (decoded_branch_instruction) begin
                branch_instruction_dist[scheduled_warp_slot] = 1'b1;
                nzp_cmp_value_dist[scheduled_warp_slot] = decoded_nzp_cmp_value;
            end
        end
    end

    genvar i;
    generate
        for (i = 0; i < NUM_WARP_SLOTS; i = i + 1) begin : pc_slots
            nzp #(
                .DATA_BITS(DATA_BITS)
            ) nzp_inst(
                .clk(clk),
                .rstn(rstn),

                // From admitter
                .admit_valid(admit_valid_dist[i]),

                // From decoder
                .nzp_cmp_value(nzp_cmp_value_dist[i]),
                .nzp_reg_write_en(nzp_reg_write_en_dist[i]),

                // From ALU
                .nzp_data_in(execution_result),

                // To program counter
                .branch_enabled(branch_enabled_dist[i])
            );
            
            pc #(
                .INSTR_MEM_DEPTH(INSTR_MEM_DEPTH),
                .INSTR_MEM_ADDR_BITS(INSTR_MEM_ADDR_BITS)
            ) pc_inst (
                .clk(clk),
                .rstn(rstn),

                // From decoder
                .branch_instruction(branch_instruction_dist[i]),
                .imm_addr(decoded_immediate_address),
                .pc_en(pc_en_dist[i]),

                // From admitter
                .admit_valid(admit_valid_dist[i]),

                // From NZP module
                .nzp_branch_enabled(branch_enabled_dist[i]),
                
                // Program counter output
                .pc_out(pc_out[i])
            );
        end
    endgenerate
endmodule
