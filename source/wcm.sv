
`timescale 1ns/1ps

/*
Warp Context Manager (WCM)

Maintains the state of one resident warp slot.

1. empty:
   1 = empty
   0 = occupied

2. ready:
   1 = resident warp ready for execution
   0 = stalled / sleeping

3. warp_id:
   Warp ID within the thread block

4. active_mask:
   Active lanes belonging to the resident warp
*/

module wcm #(
    parameter int NUM_WARP_SLOTS = 4,
    parameter int NUM_WARPS      = 8,
    parameter int WARP_SIZE      = 4,

    parameter int WARP_BITS = $clog2(NUM_WARPS),
    parameter int SLOT_BITS = $clog2(NUM_WARP_SLOTS)
)(
    input logic clk,
    input logic rstn,

    // Control events
    input logic admit_event,
    input logic retire_event,
    input logic mask_update_event,
    input logic mem_req_start,
    input logic mem_req_done,

    // Warp admission information
    input logic [WARP_BITS-1:0] warp_id_in,
    input logic [WARP_SIZE-1:0] admit_active_mask_in,

    // Execution-time active mask update
    input logic [WARP_SIZE-1:0] updated_active_mask_in,

    // Persistent warp slot state
    output logic empty,
    output logic ready,
    output logic [WARP_BITS-1:0] warp_id,
    output logic [WARP_SIZE-1:0] active_mask
);

    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            empty       <= 1'b1;
            ready       <= 1'b0;
            warp_id     <= '0;
            active_mask <= '0;
        end
        else begin

            // Highest priority: retire resident warp
            if (retire_event) begin
                empty       <= 1'b1;
                ready       <= 1'b0;
                warp_id     <= '0;
                active_mask <= '0;
            end

            // Admit new warp
            else if (admit_event) begin
                empty       <= 1'b0;
                ready       <= 1'b1;
                warp_id     <= warp_id_in;
                active_mask <= admit_active_mask_in;
            end

            // Update occupied warp slot
            else if (!empty) begin

                // Active mask update
                if (mask_update_event) begin
                    active_mask <= updated_active_mask_in;
                end

                // Memory request accepted: sleep
                if (mem_req_start) begin
                    ready <= 1'b0;
                end

                // Memory operation completed: wake
                else if (mem_req_done) begin
                    ready <= 1'b1;
                end
            end
        end
    end
endmodule


/*
Warp Context Manager Bank

Maintains warp state for all resident warp slots.

Supports:
- Warp admission
- Warp retirement
- Active mask updates
- Memory request stalls
- Simultaneous scalar/vector memory completions
*/

module wcm_bank #(
    parameter int NUM_CORES      = 2,
    parameter int NUM_WARP_SLOTS = 4,
    parameter int NUM_WARPS      = 8,
    parameter int WARP_SIZE      = 4,

    parameter int CORE_BITS = $clog2(NUM_CORES),
    parameter int SLOT_BITS = $clog2(NUM_WARP_SLOTS),
    parameter int WARP_BITS = $clog2(NUM_WARPS),
    parameter int TAG_BITS  = CORE_BITS + SLOT_BITS
)(
    input logic clk,
    input logic rstn,

    // Admission event
    input logic admit_valid,
    input logic [SLOT_BITS-1:0] admit_slot,
    input logic [WARP_BITS-1:0] admit_warp_id,
    input logic [WARP_SIZE-1:0] admit_active_mask,

    // From decoder
    input logic mem_read_request,
    input logic mem_write_request,

    // From scheduler
    input logic issue_valid,
    input logic [SLOT_BITS-1:0] scheduled_warp_slot,

    // From LSU
    input logic write_accepted,
    input logic [TAG_BITS-1:0] write_accepted_tag,
    
    // From register writeback manager
    input logic scalar_data_wb_complete,
    input logic [TAG_BITS-1:0] scalar_data_wb_tag,

    input logic vector_data_wb_complete,
    input logic [TAG_BITS-1:0] vector_data_wb_tag,

    // Active mask update
    input logic active_mask_update_valid,
    input logic [SLOT_BITS-1:0] active_mask_update_slot,
    input logic [WARP_SIZE-1:0] active_mask_update_data,

    // Retire event
    input logic retire_valid,
    input logic [SLOT_BITS-1:0] retire_slot,

    // Persistent warp slot state
    output logic [NUM_WARP_SLOTS-1:0] warp_slot_empty_mask,
    output logic [NUM_WARP_SLOTS-1:0] warp_slot_ready_mask,
    output logic [NUM_WARP_SLOTS-1:0][WARP_BITS-1:0] warp_ids,
    output logic [NUM_WARP_SLOTS-1:0][WARP_SIZE-1:0] active_masks
);

    // Distributed control signals
    logic [NUM_WARP_SLOTS-1:0] admit_valid_dist;
    logic [NUM_WARP_SLOTS-1:0] retire_valid_dist;
    logic [NUM_WARP_SLOTS-1:0] active_mask_update_valid_dist;
    logic [NUM_WARP_SLOTS-1:0] mem_request_start_dist;
    logic [NUM_WARP_SLOTS-1:0] mem_request_done_mask;


    always @(*) begin
        // Defaults
        admit_valid_dist              = '0;
        retire_valid_dist             = '0;
        active_mask_update_valid_dist = '0;
        mem_request_start_dist        = '0;
        mem_request_done_mask         = '0;

        // Warp admission
        if (admit_valid) begin
            admit_valid_dist[admit_slot] = 1'b1;
        end

        // Warp retirement
        if (issue_valid && retire_valid) begin
            retire_valid_dist[retire_slot] = 1'b1;
        end

        // Active mask update
        if (active_mask_update_valid) begin
            active_mask_update_valid_dist[active_mask_update_slot] = 1'b1;
        end

        // Memory request issued
        if (issue_valid & (mem_read_request || mem_write_request)) begin
            mem_request_start_dist[scheduled_warp_slot] = 1'b1;
        end

        // Scalar memory writeback completion
        if (scalar_data_wb_complete) begin
            mem_request_done_mask[scalar_data_wb_tag[SLOT_BITS-1:0]] = 1'b1;
        end

        // Vector memory writeback completion
        if (vector_data_wb_complete) begin
            mem_request_done_mask[vector_data_wb_tag[SLOT_BITS-1:0]] = 1'b1;
        end
        
        // Memory write successfully queued in LSU
        if (write_accepted)
            mem_request_done_mask[write_accepted_tag[SLOT_BITS-1:0]] = 1'b1;
        end

    genvar slot;
    generate
        for (slot = 0; slot < NUM_WARP_SLOTS; slot = slot + 1) begin : wcm_slot

            wcm #(
                .NUM_WARP_SLOTS(NUM_WARP_SLOTS),
                .NUM_WARPS(NUM_WARPS),
                .WARP_SIZE(WARP_SIZE),
                .WARP_BITS(WARP_BITS),
                .SLOT_BITS(SLOT_BITS)
            ) wcm_inst (

                // Clock and reset
                .clk(clk),
                .rstn(rstn),

                // Distributed control events
                .admit_event(admit_valid_dist[slot]),
                .retire_event(retire_valid_dist[slot]),
                .mask_update_event(active_mask_update_valid_dist[slot]),
                .mem_req_start(mem_request_start_dist[slot]),
                .mem_req_done(mem_request_done_mask[slot]),

                // Admission information
                .warp_id_in(admit_warp_id),
                .admit_active_mask_in(admit_active_mask),

                // Execution-time mask updates
                .updated_active_mask_in(active_mask_update_data),

                // Persistent warp slot state
                .empty(warp_slot_empty_mask[slot]),
                .ready(warp_slot_ready_mask[slot]),
                .warp_id(warp_ids[slot]),
                .active_mask(active_masks[slot])
            );
        end
    endgenerate
endmodule
