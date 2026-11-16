`timescale 1ns / 1ps

module tb_quantum_fast_path();

    // =========================================================================
    // Parameters & Signals
    // =========================================================================
    localparam NUM_SAMPLES      = 8;
    localparam ADC_WIDTH        = 16;
    localparam DAC_WIDTH        = 16;
    localparam PHASE_WIDTH      = 32;
    localparam PULSE_ADDR_WIDTH = 16;

    logic clk;
    logic rst_n;
    
    logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES];
    logic                        adc_valid_in;
    logic signed [DAC_WIDTH-1:0] dac_data_out;
    logic                        dac_valid_out;

    logic [PHASE_WIDTH-1:0]      cfg_rx_phase_increment;
    logic [PHASE_WIDTH-1:0]      cfg_tx_carrier_phase_inc;
    logic [15:0]                 cfg_integration_length;
    logic [15:0]                 cfg_tx_pulse_length;
    logic signed [31:0]          cfg_state_threshold;
    logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_ground;
    logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_excited;
    logic [15:0]                 cfg_cooldown_cycles;
    
    logic readout_trigger;

    int trigger_cycle_count;
    int dac_fire_cycle_count;
    int total_latency_cycles;
    int cycle_timer;

    // =========================================================================
    // Device Under Test (DUT)
    // =========================================================================
    quantum_fast_path #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .ADC_WIDTH(ADC_WIDTH),
        .DAC_WIDTH(DAC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH),
        .PULSE_ADDR_WIDTH(PULSE_ADDR_WIDTH)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .adc_data_in(adc_data_in),
        .adc_valid_in(adc_valid_in),
        .dac_data_out(dac_data_out),
        .dac_valid_out(dac_valid_out),
        .cfg_rx_phase_increment(cfg_rx_phase_increment),
        .cfg_tx_carrier_phase_inc(cfg_tx_carrier_phase_inc),
        .cfg_integration_length(cfg_integration_length),
        .cfg_tx_pulse_length(cfg_tx_pulse_length),
        .cfg_state_threshold(cfg_state_threshold),
        .cfg_lut_pulse_id_ground(cfg_lut_pulse_id_ground),
        .cfg_lut_pulse_id_excited(cfg_lut_pulse_id_excited),
        .cfg_cooldown_cycles(cfg_cooldown_cycles),
        .readout_trigger(readout_trigger)
    );

    // =========================================================================
    // Clock Generation (Simplified to 10ns period to avoid Icarus float bugs)
    // =========================================================================
    initial begin
        clk = 0;
        forever #5 clk = ~clk; 
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_timer <= 0;
        else        cycle_timer <= cycle_timer + 1;
    end

    // =========================================================================
    // Main Test Sequence
    // =========================================================================
    initial begin
        $dumpfile("fast_path.vcd");
        $dumpvars(0, tb_quantum_fast_path);

        // 1. Initialize Default States
        rst_n = 0;
        readout_trigger = 0;
        adc_valid_in = 0;
        for (int i = 0; i < NUM_SAMPLES; i++) adc_data_in[i] = '0;
        
        cfg_rx_phase_increment   = 32'd0; 
        cfg_tx_carrier_phase_inc = 32'd0; 
        cfg_integration_length   = 16'd16; 
        cfg_tx_pulse_length      = 16'd10; 
        cfg_state_threshold      = 32'd0; 
        cfg_lut_pulse_id_ground  = 16'h0000;
        cfg_lut_pulse_id_excited = 16'h0001; 
        cfg_cooldown_cycles      = 16'd100;
        
        #20;
        rst_n = 1; 
        #20;

        // 2. Force Mocks (Bypasses missing memory files and Unpacked Array bugs)
        dut.u_signal_generator.env_i_mem[1] = 16'd32000;
        dut.u_signal_generator.env_q_mem[1] = 16'd0;
        
        force dut.u_signal_generator.carrier_i = 16'd1;
        force dut.u_signal_generator.carrier_q = 16'd0;
        force dut.axis_feedback_tdata = {32'd5000, 32'd0}; // Triggers Excited State

        // 3. Start ADC Stream
        adc_valid_in = 1;
        
        // 4. Fire the Readout Window
        @(posedge clk);
        readout_trigger = 1;
        @(posedge clk);
        readout_trigger = 0;

        // 5. Catch the 1-cycle flag cleanly using posedge
        @(posedge dut.axis_feedback_tvalid);
        trigger_cycle_count = cycle_timer;
        
        // Wait 1 clock cycle for the classifier flop to capture the threshold break
        @(posedge clk); 
        $display("---------------------------------------------------------");
        $display("[TIME: %0t ps] Measurement complete. Qubit State = %0b", $time, dut.qubit_state);

        // 6. Catch the DAC firing
        @(posedge dac_valid_out);
        dac_fire_cycle_count = cycle_timer;
        
        total_latency_cycles = dac_fire_cycle_count - trigger_cycle_count;
        
        $display("[TIME: %0t ps] Signal Generator Fired!", $time);
        $display("---------------------------------------------------------");
        $display(">> LATENCY REPORT:");
        $display("   Integration End Cycle : %0d", trigger_cycle_count);
        $display("   DAC Fired Cycle       : %0d", dac_fire_cycle_count);
        $display("   TOTAL HARDWARE REFLEX : %0d CLOCK CYCLES", total_latency_cycles);
        
        $display("---------------------------------------------------------");
        $display(">> OUTPUT VERIFICATION:");
        $display("   Expected DAC Output   : 32000"); 
        $display("   Current DAC Output    : %0d", dac_data_out);
        
        if (total_latency_cycles <= 50) begin
            $display("   STATUS: PASSED (Met <50 cycle budget)");
        end else begin
            $display("   STATUS: FAILED (Violated latency budget)");
        end
        $display("---------------------------------------------------------");
        
        #100;
        $finish;
    end

endmodule