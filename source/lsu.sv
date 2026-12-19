/*
The following assumptions are made for the first version of this LSU:
1. All lanes are active.
2. Each lane accesses one 16-bit value.
3. All four lanes access the same aligned 64-bit memory word.
4. Lane i accesses subword i of that word.
5. Lane 0 therefore provides the base/aligned memory-word address.
6. Strided, permuted, and uncoalesced accesses are not supported.
7. To prevent memory request overflow, Q_SIZE = NUM_WARP_SLOTS
8. A slot cannot issue another memory request while a previously
issued one is outstanding. 
*/

`timescale 1ns / 1ps

module lsu #(
    parameter int NUM_BANKS     = 4,
    parameter int NUM_ROWS      = 8,
    parameter int NUM_REGS      = 16,

    parameter int DATA_BITS    = 16,
    parameter int MEM_BITS     = 64,
    parameter int TAG_BITS     = 3,
    parameter int NUM_SUBWORDS  = MEM_BITS / DATA_BITS,

    parameter int NUM_WARP_SLOTS = 4,
    parameter int WARP_SIZE     = 4,
    parameter int Q_SIZE        = 4,

    parameter int BANK_BITS     = $clog2(NUM_BANKS),
    parameter int ROW_BITS      = $clog2(NUM_ROWS),
    parameter int SUBWORD_BITS  = $clog2(NUM_SUBWORDS),
    parameter int REG_ADDR_BITS = $clog2(NUM_REGS),
    parameter int SLOT_BITS     = $clog2(NUM_WARP_SLOTS),
    parameter int Q_PTR_BITS    = $clog2(Q_SIZE),
    parameter int BYTE_BITS     = $clog2(DATA_BITS / 8),

    parameter int MEM_ADDR_BITS = BANK_BITS + ROW_BITS + SUBWORD_BITS + BYTE_BITS
    // parameter int MEM_ADDR_BITS   = BANK_BITS + ROW_BITS + SUBWORD_BITS
    
)(
    input logic clk,
    input logic rstn,

    // From decoder
    input logic reg_type,
    input logic mem_write,
    input logic mem_read,
    // input logic [MEM_ADDR_BITS-1:0] scalar_mem_addr,
    input logic [MEM_ADDR_BITS-1:0] scalar_mem_addr_v2,
    input logic [DATA_BITS-1:0] scalar_wdata,
    // input logic [WARP_SIZE-1:0][MEM_ADDR_BITS-1:0] vector_mem_addr,
    input logic [WARP_SIZE-1:0][MEM_ADDR_BITS-1:0] vector_mem_addr_v2,
    input logic [WARP_SIZE-1:0] [DATA_BITS-1:0] vector_wdata,

    input   logic [REG_ADDR_BITS-1:0] dest_reg_addr,

    // From warp context manager
    input logic [TAG_BITS-1:0] tag_wcm_to_lsu,
    input logic [WARP_SIZE-1:0] wcm_active_mask,

    // To memory controller
    output logic mem_read_en,
    output logic mem_write_en,
    output logic [MEM_ADDR_BITS-1:0] mem_addr,
    output logic [MEM_BITS-1:0] mem_write_data,
    output logic [NUM_SUBWORDS-1:0] write_subword_mask,
    output logic [TAG_BITS-1:0] tag_lsu_to_ctl,

    // Feedback from memory controller
    input   logic [TAG_BITS-1:0]    tag_ctl_to_lsu,
    input   logic [MEM_BITS-1:0]    mem_read_data,
    input   logic                   mem_read_valid,
    input   logic                   mem_ready,
    
    // Writeback to core
    output  logic [TAG_BITS-1:0]                    read_tag_lsu_to_wcr,
    output  logic [TAG_BITS-1:0]                    write_tag_lsu_to_wcr,
    output  logic [WARP_SIZE-1:0] [DATA_BITS-1:0]   vector_rdata,   
    output  logic                                   wb_valid,
    output  logic [REG_ADDR_BITS-1:0]               wb_dest_reg,
    output  logic [WARP_SIZE-1:0]                   wb_active_mask,
    output  logic                                   write_accepted,
    output  logic [DATA_BITS-1:0]                   scalar_rdata,
    output  logic                                   wb_reg_type
);

    localparam int ROW_BYTES = MEM_BITS / 8;
    localparam int ROW_OFFSET_BITS = $clog2(ROW_BYTES);

    localparam logic MEM_READ     = 1'b0;
    localparam logic MEM_WRITE    = 1'b1;

    localparam logic SCALAR_REG = 1'b0;
    localparam logic VECTOR_REG = 1'b1;

    // Derived from tag
    logic [SLOT_BITS-1:0]   req_slot_id;
    logic [SLOT_BITS-1:0]   resp_slot_id;

    // Internal tracking for memory read requests
    logic [WARP_SIZE-1:0]       wb_buffer_active_mask [0:NUM_WARP_SLOTS-1];
    logic [REG_ADDR_BITS-1:0]   wb_buffer_dest_reg [0:NUM_WARP_SLOTS-1];
    logic [SUBWORD_BITS-1:0]    wb_buffer_warp_subword [0:NUM_WARP_SLOTS-1];
    logic                       wb_buffer_reg_type [0:NUM_WARP_SLOTS-1];
    
    // Writeback information
    logic [MEM_BITS-1:0]        wb_data;
    logic [SUBWORD_BITS-1:0]    wb_warp_subword;

    // Internal queue buffer
    logic                                       q_reg_type [0:Q_SIZE-1];
    logic                                       q_req_type [0:Q_SIZE-1];
    logic                                       q_empty [0:Q_SIZE-1] ;
    logic [WARP_SIZE-1:0]                       q_active_mask [0:Q_SIZE-1];
    logic [MEM_ADDR_BITS-1:0]                   q_mem_addr [0:Q_SIZE-1];
    logic [WARP_SIZE-1:0][DATA_BITS-1:0]        q_thread_wdata [0:Q_SIZE-1];
    logic [REG_ADDR_BITS-1:0]                   q_dest_reg_addr [0:Q_SIZE-1];
    logic [TAG_BITS-1:0]                        q_tag_wcm_to_lsu [0:Q_SIZE-1];
    logic [SUBWORD_BITS-1:0]                    q_scalar_subword [0:Q_SIZE-1];
    logic [DATA_BITS-1:0]                       q_scalar_wdata [0:Q_SIZE-1];
    logic [Q_PTR_BITS-1:0]                      in_ptr;
    logic [Q_PTR_BITS-1:0]                      out_ptr;

    logic [MEM_ADDR_BITS-1:0]   scalar_base_addr;
    logic [SUBWORD_BITS-1:0]    scalar_subword_eq;
    logic [SUBWORD_BITS-1:0]    scalar_subword_dq;

    // Go from pointer to actual address
    logic [MEM_ADDR_BITS-1:0] scalar_mem_addr;
    logic [WARP_SIZE-1:0][MEM_ADDR_BITS-1:0] vector_mem_addr;

    assign scalar_mem_addr = scalar_mem_addr_v2 << 1;
    always @(*) begin
        for (int i = 0; i < WARP_SIZE; i++) begin
            vector_mem_addr[i] = vector_mem_addr_v2[i] << 1;
        end
    end

    assign write_accepted = mem_ready && !q_empty[out_ptr] && (q_req_type[out_ptr] == MEM_WRITE);
    assign write_tag_lsu_to_wcr = write_accepted ? q_tag_wcm_to_lsu[out_ptr] : '0;
    assign resp_slot_id = tag_ctl_to_lsu[SLOT_BITS-1:0]; // What slot owns this incoming read response?
    
    // Convert scalar address into a base warp-wide address and a subword
    assign scalar_base_addr = {scalar_mem_addr[MEM_ADDR_BITS-1:ROW_OFFSET_BITS], {ROW_OFFSET_BITS{1'b0}}};
    // assign scalar_subword_eq = scalar_mem_addr[BYTE_BITS +: SUBWORD_BITS];
    assign scalar_subword_eq = scalar_mem_addr[SUBWORD_BITS-1:0];

    // Logic for writeback data
    always @(*) begin
        // Defaults
        scalar_rdata = '0;
        for (int i = 0; i < WARP_SIZE; i = i + 1) begin
            vector_rdata[i] = '0;
        end

        if (wb_valid) begin
            if (wb_reg_type == SCALAR_REG) begin
                scalar_rdata =  wb_data[wb_warp_subword*DATA_BITS +: DATA_BITS];
            end 
            else if (wb_reg_type == VECTOR_REG) begin
                for (int lane = 0; lane < WARP_SIZE; lane = lane + 1) begin
                    if (wb_active_mask[lane])
                        vector_rdata[lane] = wb_data[lane*DATA_BITS +: DATA_BITS];
                end               
            end      
        end
    end

    // Logic to interface LSU with controller
    always @(*) begin
        // Defaults
        mem_addr                = '0;
        mem_read_en             = '0;
        mem_write_en            = '0;
        mem_write_data          = '0;
        write_subword_mask      = '0;
        req_slot_id             = '0;
        tag_lsu_to_ctl          = '0;
        scalar_subword_dq   = '0;
        
        if (!q_empty[out_ptr]) begin
            mem_addr                = q_mem_addr[out_ptr];                      // Coalesced mem access for v1
            req_slot_id             = q_tag_wcm_to_lsu[out_ptr][SLOT_BITS-1:0]; // Slot issuing the memory transaction
            scalar_subword_dq   = q_scalar_subword[out_ptr];
                        
            if (q_req_type[out_ptr] == MEM_READ) begin
                mem_read_en = 1'b1;
                tag_lsu_to_ctl = q_tag_wcm_to_lsu[out_ptr];
            end
            
            else if (q_req_type[out_ptr] == MEM_WRITE) begin
                mem_write_en = 1'b1;

                if (q_reg_type[out_ptr] == SCALAR_REG) begin
                    mem_write_data[scalar_subword_dq*DATA_BITS +: DATA_BITS] = q_scalar_wdata[out_ptr];
                    write_subword_mask[scalar_subword_dq] = 1'b1;
                end

                else if (q_reg_type[out_ptr] == VECTOR_REG) begin
                    // Populate different segments of memory data from threads based on offset
                    for (int lane = 0; lane < WARP_SIZE; lane = lane + 1) begin
                        if (q_active_mask[out_ptr][lane]) begin
                            mem_write_data[lane*DATA_BITS +: DATA_BITS] = q_thread_wdata[out_ptr][lane];
                            write_subword_mask[lane] = 1'b1;
                        end 
                    end                    
                end
            end
        end
    end

    always @(posedge clk or negedge rstn) begin
        if(!rstn) begin
            // Reset writeback info
            wb_valid            <= '0;
            wb_dest_reg         <= '0;
            wb_active_mask      <= '0;
            wb_data             <= '0;
            wb_reg_type         <= '0;
            wb_warp_subword     <= '0;
            read_tag_lsu_to_wcr <= '0;

            // Reset enqueue and dequeue pointers
            in_ptr  <= '0;
            out_ptr <= '0;

            // Reset tracking registers
            for (int i = 0; i < NUM_WARP_SLOTS; i++) begin
                wb_buffer_reg_type[i]     <= '0;
                wb_buffer_dest_reg[i]     <= '0;
                wb_buffer_active_mask[i]  <= '0;
                wb_buffer_warp_subword[i] <= '0;
            end

            // Marks all queue entries as empty
            for (int i = 0; i < Q_SIZE; i = i + 1) begin
                q_empty[i]          <= 1'b1;
            end

        end else begin
            // Reset to 0 on every clock edge
            wb_valid            <= '0;
            read_tag_lsu_to_wcr <= '0;

            // ENQUEUE LOGIC
            // Memory read request and queue is empty
            if (mem_read && q_empty[in_ptr]) begin
                q_reg_type[in_ptr]          <= reg_type;
                q_req_type[in_ptr]          <= MEM_READ;
                q_dest_reg_addr[in_ptr]     <= dest_reg_addr;
                q_tag_wcm_to_lsu[in_ptr]    <= tag_wcm_to_lsu;

                // Read request is coming from a warp register
                if (reg_type == SCALAR_REG) begin
                    q_mem_addr[in_ptr]      <= scalar_base_addr;
                    q_scalar_subword[in_ptr]  <= scalar_subword_eq;
                    q_active_mask[in_ptr] <= '0;
                end

                // Read request is coming from a thread register
                else if (reg_type == VECTOR_REG) begin
                    q_active_mask[in_ptr] <= wcm_active_mask;
                    q_mem_addr[in_ptr]      <= vector_mem_addr[0];        // Coalesced memory access
                    q_scalar_subword[in_ptr]  <= '0;
                end

                // Mark slot as filled and increment pointer
                q_empty[in_ptr] <= '0;
                in_ptr <= in_ptr + 1;
            end 
            
            // Memory write request and queue is empty
            else if (mem_write && q_empty[in_ptr]) begin
                q_reg_type[in_ptr]          <= reg_type;
                q_req_type[in_ptr]          <= MEM_WRITE;
                q_tag_wcm_to_lsu[in_ptr]    <= tag_wcm_to_lsu;
                
                // Write data is coming from a warp register
                if (reg_type == SCALAR_REG) begin
                    q_mem_addr[in_ptr]      <= scalar_base_addr;
                    q_scalar_wdata[in_ptr]    <= scalar_wdata;
                    q_scalar_subword[in_ptr]  <= scalar_subword_eq;
                    q_active_mask[in_ptr] <= '0;
                end 

                // Write data is coming from a thread register
                else if (reg_type == VECTOR_REG) begin
                    q_active_mask[in_ptr] <= wcm_active_mask;
                    q_mem_addr[in_ptr]      <= vector_mem_addr[0];  // Coalesced memory access
                    q_scalar_subword[in_ptr]  <= '0;
                    for (int i = 0; i < WARP_SIZE; i = i + 1) begin
                        q_thread_wdata[in_ptr][i]   <= vector_wdata[i];                        
                    end                   
                end

                // Mark slot as filled and increment pointer
                q_empty[in_ptr] <= '0;
                in_ptr <= in_ptr + 1;
            end

            // DEQUEUE LOGIC
            // Memory is ready to accept requests and queue isn't empty
            if (mem_ready && !q_empty[out_ptr]) begin

                // Capture writeback information for memory loads
                if (q_req_type[out_ptr] == MEM_READ) begin
                    wb_buffer_reg_type[req_slot_id]     <= q_reg_type[out_ptr];             // Scalar or vector reg?
                    wb_buffer_dest_reg[req_slot_id]     <= q_dest_reg_addr[out_ptr];        // Return address in register file
                    wb_buffer_active_mask[req_slot_id]  <= q_active_mask[out_ptr];        // Active threads
                    wb_buffer_warp_subword[req_slot_id] <= q_scalar_subword[out_ptr];   // Capture subword for scalar reg reads
                end
                
                // Mark slot as empty an increment outgoing pointer
                q_empty[out_ptr] <= 1'b1;
                out_ptr <= out_ptr + 1;
            end
            
            // A memory load data has been returned         
            if (mem_read_valid) begin  
                read_tag_lsu_to_wcr <= tag_ctl_to_lsu;              // Route returned issuing core/warp info to LSU
                wb_data             <= mem_read_data;               // Get mem data for parsing                
                
                wb_valid    <= 1'b1;                        // Inform LSU a read request is back
                
                wb_dest_reg     <= wb_buffer_dest_reg[resp_slot_id];        // Retrieve destination reg address
                wb_active_mask  <= wb_buffer_active_mask[resp_slot_id];     // Retrieve active mask for thread register writeback
                wb_warp_subword <= wb_buffer_warp_subword[resp_slot_id];    // Get subword for warp register writeback
                wb_reg_type     <= wb_buffer_reg_type[resp_slot_id];        // Retrieve register type
            end
        end
    end
endmodule