`timescale 1ns/1ps

module gpu #(
    parameter int NUM_CORES = 2,
    parameter int NUM_BANKS = 4,
    parameter int NUM_ROWS  = 8,
    parameter int NUM_REGS  = 16,

    parameter int MEM_BITS  = 64,
    parameter int DATA_BITS = 16,
    parameter int TAG_BITS  = 3,
    parameter int NUM_SUBWORDS = MEM_BITS / DATA_BITS,
    parameter int INSTR_MEM_DEPTH = 256,

    parameter int NUM_WARP_SLOTS = 4,
    parameter int WARP_SIZE = 4,
    parameter int MAX_BLOCKS = 4,
    parameter int MAX_BLOCK_SIZE = 16,
    parameter int Q_SIZE = 4,

    parameter int CORE_BITS     = $clog2(NUM_CORES),
    parameter int BANK_BITS     = $clog2(NUM_BANKS),
    parameter int ROW_BITS      = $clog2(NUM_ROWS),
    parameter int SUBWORD_BITS  = $clog2(NUM_SUBWORDS),
    parameter int REG_ADDR_BITS = $clog2(NUM_REGS),
    parameter int SLOT_BITS     = $clog2(NUM_WARP_SLOTS),
    parameter int Q_PTR_BITS    = $clog2(Q_SIZE),
    parameter int WARP_BITS     = $clog2(WARP_SIZE),
    parameter int BYTE_BITS     = $clog2(DATA_BITS / 8),
    parameter int BLOCK_ID_BITS = $clog2(MAX_BLOCKS + 1),
    parameter int BLOCK_SIZE_BITS = $clog2(MAX_BLOCK_SIZE + 1),

    parameter int MEM_ADDR_BITS   = BANK_BITS + ROW_BITS + SUBWORD_BITS + BYTE_BITS,

    parameter int INSTR_MEM_ADDR_BITS = $clog2(INSTR_MEM_DEPTH),
    parameter int INSTR_BITS = 32,

    parameter int T_RL  = 6,    // Memory read latency
    parameter int T_WL  = 6     // Memory write latency
)(
    input logic clk,
    input logic rstn,

    input logic kernel_launch_valid, // Strobe this signal to launch a kernel
    input logic [BLOCK_SIZE_BITS-1:0] num_threads_per_block,
    input logic [BLOCK_ID_BITS-1:0] num_blocks
);

    localparam logic CMD_READ   = 1'b0;
    localparam logic CMD_WRITE  = 1'b1;
    
    // Core index
    logic [CORE_BITS-1:0] core;

    // From program counter
    logic [NUM_WARP_SLOTS-1:0][INSTR_MEM_ADDR_BITS-1:0] pc_out;

    // From instruction buffer
    logic [INSTR_BITS-1:0] instr;

    // From decoder
    logic [2:0] decoded_alu_op_mode;
    logic decoded_vector_alu_operation;
    logic decoded_scalar_broadcast_operation;
    logic decoded_scalar_alu_operation;
    logic decoded_vector_reduce_operation;
    logic decoded_reg_mov;
    logic decoded_load_immediate;
    logic decoded_halt;
    logic decoded_mem_write;
    logic decoded_mem_read;
    logic decoded_reg_type;
    logic [REG_ADDR_BITS-1:0] decoded_reg_A_addr;
    logic [REG_ADDR_BITS-1:0] decoded_reg_B_addr;
    logic [REG_ADDR_BITS-1:0] decoded_reg_C_addr;
    logic signed [DATA_BITS-1:0] decoded_immediate_value;
    logic decoded_nzp_reg_write_en;
    logic decoded_branch_instruction;
    logic [2:0] decoded_nzp_cmp_value;
    logic [INSTR_MEM_ADDR_BITS-1:0] decoded_immediate_address;

    logic [MEM_ADDR_BITS-1:0] scalar_mem_addr;
    logic [WARP_SIZE-1:0][MEM_ADDR_BITS-1:0] vector_mem_addr;

    // Warp tracking from WCM
    logic [NUM_WARP_SLOTS-1:0] warp_slot_ready_mask;
    logic [NUM_WARP_SLOTS-1:0] warp_slot_empty_mask;
    logic [NUM_WARP_SLOTS-1:0][WARP_BITS-1:0] warp_ids;
    logic [NUM_WARP_SLOTS-1:0][WARP_SIZE-1:0] active_masks;

    // Derived from active_masks and scheduled_warp_slot
    logic [WARP_SIZE-1:0] wcm_active_mask;

    // Output from admitter
    logic admit_valid;
    logic [SLOT_BITS-1:0] admit_slot;
    logic [BLOCK_ID_BITS-1:0] admit_block_id;
    logic [WARP_BITS-1:0] admit_warp_id;
    logic [BLOCK_SIZE_BITS-1:0] admit_block_dim;
    logic [WARP_SIZE-1:0] admit_active_mask;

    // From scheduler
    logic [SLOT_BITS-1:0] scheduled_warp_slot;
    logic issue_valid;

    // Writeback register arbitration
    logic scalar_data_wb_complete;
    logic [TAG_BITS-1:0] scalar_data_wb_tag;
    logic vector_data_wb_complete;
    logic [TAG_BITS-1:0] vector_data_wb_tag;

    logic [REG_ADDR_BITS-1:0] scalar_reg_write_addr;
    logic [DATA_BITS-1:0] scalar_reg_write_data;
    logic [NUM_WARP_SLOTS-1:0] scalar_reg_write_en_mask;

    logic [REG_ADDR_BITS-1:0] vector_reg_write_addr;
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_reg_write_data;
    logic [NUM_WARP_SLOTS-1:0][WARP_SIZE-1:0] vector_reg_write_en_mask;

    // From scalar ALU
    logic [DATA_BITS-1:0] scalar_alu_result;
    logic scalar_overflow;

    // From vector ALU
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_alu_result;
    logic [DATA_BITS-1:0] reduction_result;
    logic [WARP_SIZE-1:0] vector_overflow;

    // From broadcast operation
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] broadcast_data_out;

    // From scalar register
    logic [DATA_BITS-1:0] scalar_reg_A_data;
    logic [DATA_BITS-1:0] scalar_reg_B_data;

    // From vector register
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_reg_A_data;
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] vector_reg_B_data;

    // LSU output to memory controller
    logic mem_read_en;
    logic mem_write_en;
    logic [MEM_ADDR_BITS-1:0] mem_addr;
    logic [MEM_BITS-1:0] mem_write_data;
    logic [NUM_SUBWORDS-1:0] write_subword_mask;
    logic [TAG_BITS-1:0] tag_lsu_to_ctl;
    
    // LSU feedback to WCM
    logic wb_mem_write_accepted;
    logic [TAG_BITS-1:0] wb_mem_write_tag;

    // LSU feedback to register writeback manager
    logic wb_valid;
    logic wb_reg_type;
    logic [WARP_SIZE-1:0] wb_active_mask;
    logic [REG_ADDR_BITS-1:0] wb_dest_reg;
    logic [TAG_BITS-1:0] wb_mem_read_tag;
    logic [DATA_BITS-1:0] wb_scalar_rdata;
    logic [WARP_SIZE-1:0][DATA_BITS-1:0] wb_vector_rdata;

    // From controller to data memory
    logic req_valid_mask;
    logic req_type;
    logic [BANK_BITS-1:0] req_bank;
    logic [ROW_BITS-1:0] req_row;
    logic [MEM_BITS-1:0] wdata_out;
    logic [NUM_SUBWORDS-1:0] subword_mask_out;
    logic [TAG_BITS-1:0] tag_ctl_to_mem;

    // From controller feedback to LSU
    logic mem_ready;
    logic [MEM_BITS-1:0] rdata_out;
    logic rdata_out_valid;
    logic [TAG_BITS-1:0] tag_ctl_to_lsu;

    // Feedback from memory
    logic [MEM_BITS-1:0] mem_read_data;
    logic mem_read_data_valid;
    logic mem_bank_ready;
    logic [TAG_BITS-1:0] tag_mem_to_ctl;

    // Dervied from core and scheduled warp slot
    logic [TAG_BITS-1:0] tag_wcm_to_lsu;

    assign core = '0;
    assign tag_wcm_to_lsu = {core, scheduled_warp_slot};
    assign wcm_active_mask = active_masks[scheduled_warp_slot];

    // Workaround to convert Q8.8 data into integers for memory addressing
    genvar i;
    generate
        for (i = 0; i < WARP_SIZE; i++) begin: vec_addr_parser_array
            address_parser #(
                .DATA_BITS(DATA_BITS),
                .MEM_BITS(MEM_BITS),
                .NUM_BANKS(NUM_BANKS),
                .NUM_ROWS(NUM_ROWS)
            ) vec_addr_parser_inst(
                .mem_read(decoded_mem_read),
                .mem_write(decoded_mem_write),
                .data_in(vector_reg_B_data[i]),
                .address_out(vector_mem_addr[i])
            );
        end
    endgenerate

    address_parser #(
        .DATA_BITS(DATA_BITS),
        .MEM_BITS(MEM_BITS),
        .NUM_BANKS(NUM_BANKS),
        .NUM_ROWS(NUM_ROWS)
    ) scalar_addr_parser_inst(
        .mem_read(decoded_mem_read),
        .mem_write(decoded_mem_write),
        .data_in(scalar_reg_B_data),
        .address_out(scalar_mem_addr)
    );

    admitter #(
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .WARP_SIZE(WARP_SIZE),
        .SLOT_BITS(SLOT_BITS),
        .WARP_BITS(WARP_BITS),
        .MAX_BLOCKS(MAX_BLOCKS),
        .MAX_BLOCK_SIZE(MAX_BLOCK_SIZE)
    ) admitter_inst(
        .clk(clk),
        .rstn(rstn),

        // Kernel launch
        .kernel_launch_valid(kernel_launch_valid),

        // Kernel launch parameters
        .num_threads_per_block(num_threads_per_block),
        .num_blocks(num_blocks),

        // From WCM
        .warp_slot_empty_mask(warp_slot_empty_mask),

        // To WCM and register banks
        .admit_valid(admit_valid),
        .admit_slot(admit_slot),
        .admit_block_id(admit_block_id),
        .admit_warp_id(admit_warp_id),
        .admit_block_dim(admit_block_dim),
        .admit_active_mask(admit_active_mask)
    );

    scheduler scheduler_inst(
        .clk(clk),
        .rstn(rstn),

        // From WCM
        .warp_slot_ready_mask(warp_slot_ready_mask),
        .warp_slot_empty_mask(warp_slot_empty_mask),

        // To everyone needing to know
        .issue_valid(issue_valid),
        .scheduled_warp_slot(scheduled_warp_slot)
    );
    
    // Collection: One for each slot
    wcm_bank #(
        .NUM_CORES(NUM_CORES),
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .WARP_SIZE(WARP_SIZE),
        .CORE_BITS(CORE_BITS),
        .SLOT_BITS(SLOT_BITS),
        .WARP_BITS(WARP_BITS),
        .TAG_BITS(TAG_BITS)
    ) wcm_bank_inst(
        .clk(clk),
        .rstn(rstn),

        // From admitter
        .admit_valid(admit_valid),
        .admit_slot(admit_slot),
        .admit_warp_id(admit_warp_id),
        .admit_active_mask(admit_active_mask),

        // From decoder
        .mem_read_request(decoded_mem_read),
        .mem_write_request(decoded_mem_write),
    
        // From scheduler
        .issue_valid(issue_valid),
        .scheduled_warp_slot(scheduled_warp_slot),

        // From LSU
        .write_accepted(wb_mem_write_accepted),
        .write_accepted_tag(wb_mem_write_tag),

        // From register writeback manager
        .scalar_data_wb_complete(scalar_data_wb_complete),
        .scalar_data_wb_tag(scalar_data_wb_tag),
        .vector_data_wb_complete(vector_data_wb_complete),
        .vector_data_wb_tag(vector_data_wb_tag),

        // // Active mask update
        // .active_mask_update_valid(active_mask_update_valid),
        // .active_mask_update_slot(active_mask_update_slot),
        // .active_mask_update_data(active_mask_update_data),

        // Warp retirement
        .retire_valid(decoded_halt),
        .retire_slot(scheduled_warp_slot),

        // To admitter and warp scheduler
        .warp_slot_empty_mask(warp_slot_empty_mask),
        .warp_slot_ready_mask(warp_slot_ready_mask),

        // Warp context outputs
        .warp_ids(warp_ids),
        .active_masks(active_masks)
    );

    // Collection: One for each slot
    pc_bank #(
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .SLOT_BITS(SLOT_BITS),
        .INSTR_MEM_DEPTH(INSTR_MEM_DEPTH),
        .INSTR_MEM_ADDR_BITS(INSTR_MEM_ADDR_BITS)
    ) pc_bank_inst (
        .clk(clk),
        .rstn(rstn),

        // From decoder
        .halt(decoded_halt),
        .decoded_branch_instruction(decoded_branch_instruction),
        .decoded_nzp_reg_write_en(decoded_nzp_reg_write_en),
        .decoded_nzp_cmp_value(decoded_nzp_cmp_value),
        .decoded_immediate_address(decoded_immediate_address),

        // From scalar ALU
        .execution_result(scalar_alu_result),

        // From admitter
        .admit_valid(admit_valid),
        .admit_slot(admit_slot),

        // From scheduler
        .issue_valid(issue_valid),
        .scheduled_warp_slot(scheduled_warp_slot),

        // To instruction memory buffer
        .pc_out(pc_out)
    );

    instr_mem #(
        .INSTR_MEM_DEPTH(INSTR_MEM_DEPTH),
        .INSTR_MEM_ADDR_BITS(INSTR_MEM_ADDR_BITS),
        .INSTR_BITS(INSTR_BITS)
    ) instr_mem_inst (
        // Instruction address from selected warp PC
        .instr_addr(pc_out[scheduled_warp_slot]),

        // Instruction output to decoder
        .instr(instr)
    );

    decoder #(
        .NUM_REGS(NUM_REGS),
        .REG_ADDR_BITS(REG_ADDR_BITS),
        .DATA_BITS(DATA_BITS)
    ) decoder_inst(
        // Instruction
        .instr(instr),

        .alu_op_mode(decoded_alu_op_mode),

        // Operation flags
        .vector_alu_operation(decoded_vector_alu_operation),
        .scalar_broadcast_operation(decoded_scalar_broadcast_operation),
        .scalar_alu_operation(decoded_scalar_alu_operation),
        .vector_reduce_operation(decoded_vector_reduce_operation),
        .reg_mov(decoded_reg_mov),
        .load_immediate(decoded_load_immediate),
        .halt(decoded_halt),

        // Memory access
        .mem_write(decoded_mem_write),
        .mem_read(decoded_mem_read),

        // Register type - scalar or vector?
        .reg_type(decoded_reg_type),

        // Register addresses and immediate
        .reg_A_addr(decoded_reg_A_addr),
        .reg_B_addr(decoded_reg_B_addr),
        .reg_C_addr(decoded_reg_C_addr),
        .immediate_value(decoded_immediate_value),

        // NZP
        .nzp_reg_write_en(decoded_nzp_reg_write_en),
        .branch_instruction(decoded_branch_instruction),
        .nzp_cmp_value(decoded_nzp_cmp_value),
        .immediate_address(decoded_immediate_address)
    );

    scalar_alu #(
        .DATA_BITS(DATA_BITS)
    ) scalar_alu_inst(
        // From scalar register
        .A(scalar_reg_A_data),
        .B(scalar_reg_B_data),

        // From decoder
        .alu_op_mode(decoded_alu_op_mode),

        // Outputs
        .overflow(scalar_overflow),

        // To register writeback manager
        .alu_result(scalar_alu_result)
    );

    vector_alu #(
        .WARP_SIZE(WARP_SIZE),
        .DATA_BITS(DATA_BITS)
    ) vector_alu_inst(
        // From vector register
        .vector_data_A(vector_reg_A_data),
        .vector_data_B(vector_reg_B_data),

        // From decoder
        .alu_op_mode(decoded_alu_op_mode),

        // Ignore for now?
        .overflow_vec(vector_overflow),

        // To register writeback manager
        .vector_alu_result(vector_alu_result),
        .reduce_alu_result(reduction_result)
    );

    broadcast broadcast(
        // From scalar register
        .data_in(scalar_reg_B_data),

        // To register writeback manager
        .data_out(broadcast_data_out)
    );

    reg_wb_mgr #(
        .NUM_CORES(NUM_CORES),
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .WARP_SIZE(WARP_SIZE),
        .NUM_REGS(NUM_REGS),
        .DATA_BITS(DATA_BITS),
        .CORE_BITS(CORE_BITS),
        .SLOT_BITS(SLOT_BITS),
        .REG_ADDR_BITS(REG_ADDR_BITS),
        .TAG_BITS(TAG_BITS)
    ) reg_wb_mgr_inst(
        // Clock and reset
        .clk(clk),
        .rstn(rstn),

        // From scalar register bank
        .scalar_reg_B_data(scalar_reg_B_data),

        // From decoder
        .decoded_vector_alu_operation(decoded_vector_alu_operation),
        .decoded_scalar_broadcast_operation(decoded_scalar_broadcast_operation),
        .decoded_scalar_alu_operation(decoded_scalar_alu_operation),
        .decoded_vector_reduce_operation(decoded_vector_reduce_operation),
        .decoded_reg_mov(decoded_reg_mov),
        .decoded_load_immediate(decoded_load_immediate),
        .decoded_reg_write_addr(decoded_reg_C_addr),
        .decoded_immediate_value(decoded_immediate_value),

        // From LSU
        .lsu_wb_valid(wb_valid),
        .lsu_wb_reg_type(wb_reg_type),
        .lsu_mem_read_tag(wb_mem_read_tag),
        .lsu_wb_dest_reg(wb_dest_reg),
        .lsu_wb_active_mask(wb_active_mask),
        .lsu_scalar_data(wb_scalar_rdata),
        .lsu_vector_data(wb_vector_rdata),

        // From arithmetic and logic units
        .vector_alu_result(vector_alu_result),
        .scalar_alu_result(scalar_alu_result),
        .reduction_result(reduction_result),
        .broadcast_data_out(broadcast_data_out),

        // From scheduler and WCM
        .issue_valid(issue_valid),
        .wcm_admit_valid(admit_valid),
        .wcm_active_mask(wcm_active_mask),
        .scheduled_warp_slot(scheduled_warp_slot),

        // To WCM
        .scalar_data_wb_complete(scalar_data_wb_complete),
        .scalar_data_wb_tag(scalar_data_wb_tag),
        .vector_data_wb_complete(vector_data_wb_complete),
        .vector_data_wb_tag(vector_data_wb_tag),

        // To scalar register bank
        .scalar_reg_write_addr(scalar_reg_write_addr),
        .scalar_reg_write_data(scalar_reg_write_data),
        .scalar_reg_write_en_mask(scalar_reg_write_en_mask),

        // To vector register bank
        .vector_reg_write_addr(vector_reg_write_addr),
        .vector_reg_write_data(vector_reg_write_data),
        .vector_reg_write_en_mask(vector_reg_write_en_mask)
    );

    scalar_reg_bank #(
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .NUM_REGS(NUM_REGS),
        .DATA_BITS(DATA_BITS),
        .REG_ADDR_BITS(REG_ADDR_BITS),
        .SLOT_BITS(SLOT_BITS)
    ) scalar_reg_bank_inst (
        // Clock and reset
        .clk(clk),
        .rstn(rstn),

        // From dispatcher
        .admit_valid(admit_valid),
        .admit_slot(admit_slot),
        .admit_block_id(admit_block_id),
        .admit_block_dim(admit_block_dim),

        // From warp scheduler
        .scheduled_warp_slot(scheduled_warp_slot),

        // From writeback arbitrator
        .scalar_write_en_mask(scalar_reg_write_en_mask),
        .scalar_reg_write_addr(scalar_reg_write_addr),
        .scalar_write_data(scalar_reg_write_data),

        // From decoder
        .decoded_reg_A_addr(decoded_reg_A_addr),
        .decoded_reg_B_addr(decoded_reg_B_addr),

        // To scalar ALU and writeback arbitrator
        .scalar_reg_A_data(scalar_reg_A_data),
        .scalar_reg_B_data(scalar_reg_B_data)
    );

    vector_reg_bank #(
        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .WARP_SIZE(WARP_SIZE),
        .NUM_REGS(NUM_REGS),
        .DATA_BITS(DATA_BITS),
        .REG_ADDR_BITS(REG_ADDR_BITS),
        .SLOT_BITS(SLOT_BITS)
    ) vector_reg_bank_inst (
        // Clock and reset
        .clk(clk),
        .rstn(rstn),

        // From dispatcher
        .admit_valid(admit_valid),
        .admit_slot(admit_slot),
        .admit_block_id(admit_block_id),
        .admit_block_dim(admit_block_dim),

        // From warp scheduler
        .scheduled_warp_slot(scheduled_warp_slot),

        // From writeback arbitrator
        .vector_write_en_mask(vector_reg_write_en_mask),
        .vector_reg_write_addr(vector_reg_write_addr),
        .vector_write_data(vector_reg_write_data),

        // From decoder
        .decoded_reg_A_addr(decoded_reg_A_addr),
        .decoded_reg_B_addr(decoded_reg_B_addr),

        // To vector ALU and execution datapath
        .vector_reg_A_data(vector_reg_A_data),
        .vector_reg_B_data(vector_reg_B_data)
    );

    // Load Store Unit
    lsu #(
        .NUM_BANKS(NUM_BANKS),
        .NUM_ROWS(NUM_ROWS),
        .NUM_REGS(NUM_REGS),

        .DATA_BITS(DATA_BITS),
        .MEM_BITS(MEM_BITS),
        .TAG_BITS(TAG_BITS),
        .NUM_SUBWORDS(NUM_SUBWORDS),

        .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
        .WARP_SIZE(WARP_SIZE),
        .Q_SIZE(Q_SIZE),

        .BANK_BITS(BANK_BITS),
        .ROW_BITS(ROW_BITS),
        .SUBWORD_BITS(SUBWORD_BITS),
        .REG_ADDR_BITS(REG_ADDR_BITS),
        .SLOT_BITS(SLOT_BITS),
        .Q_PTR_BITS(Q_PTR_BITS),
        // .BYTE_BITS(BYTE_BITS),
        .MEM_ADDR_BITS(MEM_ADDR_BITS)
    ) lsu_inst(
        // Clock and reset
        .clk(clk),
        .rstn(rstn),

        // From decoder and instruction issue control
        .reg_type(decoded_reg_type),
        .mem_write(decoded_mem_write),
        .mem_read(decoded_mem_read),

        // From scalar register bank / address datapath
        .scalar_mem_addr_v2(scalar_mem_addr),
        .scalar_wdata(scalar_reg_A_data),

        // From vector register bank / address datapath
        .vector_mem_addr_v2(vector_mem_addr),
        .vector_wdata(vector_reg_A_data),

        // Destination register
        .dest_reg_addr(decoded_reg_C_addr),

        // From WCM
        .tag_wcm_to_lsu(tag_wcm_to_lsu),
        .wcm_active_mask(wcm_active_mask),

        // To memory controller
        .mem_read_en(mem_read_en),
        .mem_write_en(mem_write_en),
        .mem_addr(mem_addr),
        .mem_write_data(mem_write_data),
        .write_subword_mask(write_subword_mask),
        .tag_lsu_to_ctl(tag_lsu_to_ctl),

        // From memory controller
        .tag_ctl_to_lsu(tag_ctl_to_lsu),
        .mem_read_data(rdata_out),
        .mem_read_valid(rdata_out_valid),
        .mem_ready(mem_ready),

        // To register writeback manager
        .read_tag_lsu_to_wcr(wb_mem_read_tag),
        .vector_rdata(wb_vector_rdata),
        .wb_valid(wb_valid),
        .wb_dest_reg(wb_dest_reg),
        .wb_active_mask(wb_active_mask),
        .scalar_rdata(wb_scalar_rdata),
        .wb_reg_type(wb_reg_type),

        // To WCM
        .write_accepted(wb_mem_write_accepted),
        .write_tag_lsu_to_wcr(wb_mem_write_tag)
    );


    // Controller
    controller  #(
        // .NUM_CHANNELS(NUM_CHANNELS),
        .NUM_BANKS(NUM_BANKS),
        .NUM_ROWS(NUM_ROWS),
        .NUM_SUBWORDS(NUM_SUBWORDS),

        .MEM_BITS(MEM_BITS),
        .DATA_BITS(DATA_BITS),
        .TAG_BITS(TAG_BITS),

        // .CHANNEL_BITS(CHANNEL_BITS),
        .BANK_BITS(BANK_BITS),
        .ROW_BITS(ROW_BITS),
        .SUBWORD_BITS(SUBWORD_BITS),
        .MEM_ADDR_BITS(MEM_ADDR_BITS)
    ) controller_inst(
        .clk(clk),
        .rstn(rstn),
        
        // Input from LSU
        .mem_addr(mem_addr),
        .mem_read_en(mem_read_en),
        .mem_write_en(mem_write_en),
        .wdata_in(mem_write_data),
        .subword_mask_in(write_subword_mask),
        .lsu_tag_in(tag_lsu_to_ctl),

        // Feedback to LSU
        .mem_ready(mem_ready),
        .rdata_out(rdata_out),
        .rdata_out_valid(rdata_out_valid),
        .mem_tag_out(tag_ctl_to_lsu),
        
        // Output to memory
        .req_valid_mask(req_valid_mask),
        .req_type(req_type),
        .req_bank(req_bank),
        .req_row(req_row),
        .wdata_out(wdata_out),
        .subword_mask_out(subword_mask_out),
        .lsu_tag_out(tag_ctl_to_mem),

        // Feedback from memory
        .rdata_in(mem_read_data),
        .rdata_valid(mem_read_data_valid),
        .req_ready(mem_bank_ready),
        .mem_tag_in(tag_mem_to_ctl)
    );

    data_mem #(
        .NUM_BANKS(NUM_BANKS),
        .NUM_ROWS(NUM_ROWS),

        .DATA_BITS(DATA_BITS),
        .TAG_BITS(TAG_BITS),
        .ROW_BITS(ROW_BITS),
        .BANK_BITS(BANK_BITS),

        .T_RL(T_RL),
        .T_WL(T_WL)
    ) data_mem_inst(
        .clk(clk),
        .rstn(rstn),
        
        // From controller
        .req_valid(req_valid_mask),  
        .req_type(req_type),
        .req_tag(tag_ctl_to_mem),
        .req_bank(req_bank),
        .req_row(req_row),
        .wdata(wdata_out),

        // To controller
        .req_ready(mem_bank_ready),
        .rdata(mem_read_data),
        .subword_mask(subword_mask_out),
        .rdata_valid(mem_read_data_valid),
        .rdata_tag(tag_mem_to_ctl)
    );
endmodule