module tprocessor_feedback_rx #(
    parameter int AXI_TDATA_WIDTH = 64
)(
    input  logic clk,
    input  logic rst_n,
    
    // Configuration from Slow-Path (AXI-Lite)
    input  logic signed [31:0] state_threshold,
    
    // AXI4-Stream Slave Input (From Readout Accumulator)
    input  logic [AXI_TDATA_WIDTH-1:0] s_axis_feedback_tdata,
    input  logic                       s_axis_feedback_tvalid,
    output logic                       s_axis_feedback_tready,
    
    // Output Trigger to the tProcessor's FSM/Instruction Queue
    output logic  trigger_correction,
    output logic  qubit_state
);

    // The fast-path is always ready to receive emergency feedback
    assign s_axis_feedback_tready = 1'b1;
    
    logic signed [31:0] measured_i;
    logic signed [31:0] measured_q;
    
    // Unpack the AXI stream payload
    assign measured_i = s_axis_feedback_tdata[63:32];
    assign measured_q = s_axis_feedback_tdata[31:0];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            trigger_correction <= 1'b0;
            qubit_state <= 1'b0;
        end else begin
            // Default to no trigger
            trigger_correction <= 1'b0;
            
            if (s_axis_feedback_tvalid) begin
                // Pure thresholding classification logic
                // Takes exactly 1 clock cycle to evaluate the quantum state
                if (measured_i > state_threshold) begin
                    qubit_state <= 1'b1; // e.g., Qubit is in excited state |1>
                    trigger_correction <= 1'b1; // Fire the trigger to the instruction queue
                end else begin
                    qubit_state <= 1'b0; // e.g., Qubit is in ground state |0>
                    trigger_correction <= 1'b0; // Do nothing
                end
            end
        end
    end
endmodule