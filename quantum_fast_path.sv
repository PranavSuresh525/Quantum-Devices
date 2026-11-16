module quantum_fast_path #(
    parameter int NUM_SAMPLES      = 8,
    parameter int ADC_WIDTH        = 16,
    parameter int DAC_WIDTH        = 16,
    parameter int PHASE_WIDTH      = 32,
    parameter int MIXED_WIDTH      = 32, 
    parameter int FILT_WIDTH       = 35, 
    parameter int AXI_TDATA_WIDTH  = 64,
    parameter int PULSE_ADDR_WIDTH = 16
)(
    input  logic clk,             
    input  logic rst_n,           
    
    // 1. High-Speed ADC Interface
    input  logic signed [ADC_WIDTH-1:0] adc_data_in [NUM_SAMPLES],
    input  logic                        adc_valid_in,
    
    // 2. High-Speed DAC Interface (New)
    output logic signed [DAC_WIDTH-1:0] dac_data_out,
    output logic                        dac_valid_out,

    // 3. Slow-Path Configuration Registers
    input  logic [PHASE_WIDTH-1:0]      cfg_rx_phase_increment,
    input  logic [PHASE_WIDTH-1:0]      cfg_tx_carrier_phase_inc,
    input  logic [15:0]                 cfg_integration_length,
    input  logic [15:0]                 cfg_tx_pulse_length,
    input  logic signed [31:0]          cfg_state_threshold,
    input  logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_ground,
    input  logic [PULSE_ADDR_WIDTH-1:0] cfg_lut_pulse_id_excited,
    input  logic [15:0]                 cfg_cooldown_cycles,
    
    // 4. Control Trigger
    input  logic readout_trigger 
);

    // Internal Routing Signals
    logic signed [MIXED_WIDTH-1:0] mixed_i [NUM_SAMPLES];
    logic signed [MIXED_WIDTH-1:0] mixed_q [NUM_SAMPLES];
    logic                          mixed_valid;

    logic signed [FILT_WIDTH-1:0]  filt_i;
    logic signed [FILT_WIDTH-1:0]  filt_q;
    logic                          filt_valid;

    logic [AXI_TDATA_WIDTH-1:0]    axis_feedback_tdata;
    logic                          axis_feedback_tvalid;
    logic                          axis_feedback_tready;

    logic                          trigger_correction;
    logic                          qubit_state;

    logic                          sg_instruction_valid;
    logic [PULSE_ADDR_WIDTH-1:0]   sg_pulse_addr;
    logic                          sg_ready;

    // Stage 1: Parallel Digital Down-Converter (DDC)
    parallel_dds_mixer #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .ADC_WIDTH(ADC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH)
    ) u_dds_mixer (
        .clk             (clk),
        .rst_n           (rst_n),
        .phase_increment (cfg_rx_phase_increment),
        .adc_data_in     (adc_data_in),
        .adc_valid_in    (adc_valid_in),
        .mixed_i_out     (mixed_i),
        .mixed_q_out     (mixed_q),
        .mixed_valid_out (mixed_valid)
    );

    // Stage 2: Boxcar Low-Pass Filter & Decimator
    filter_decimator #(
        .NUM_SAMPLES(NUM_SAMPLES),
        .IN_WIDTH(MIXED_WIDTH),
        .OUT_WIDTH(FILT_WIDTH)
    ) u_filter_decimator (
        .clk            (clk),
        .rst_n          (rst_n),
        .mixed_i_in     (mixed_i),
        .mixed_q_in     (mixed_q),
        .mixed_valid_in (mixed_valid),
        .filt_i_out     (filt_i),
        .filt_q_out     (filt_q),
        .filt_valid_out (filt_valid)
    );

    // Stage 3: Readout Accumulator
    readout_accumulator_axi #(
        .DATA_WIDTH(FILT_WIDTH),
        .ACCUM_WIDTH(48),
        .AXI_TDATA_WIDTH(AXI_TDATA_WIDTH)
    ) u_accumulator (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .filt_i_in              (filt_i),
        .filt_q_in              (filt_q),
        .filt_valid_in          (filt_valid),
        .readout_trigger        (readout_trigger),
        .integration_length     (cfg_integration_length),
        .m_axis_feedback_tdata  (axis_feedback_tdata),
        .m_axis_feedback_tvalid (axis_feedback_tvalid),
        .m_axis_feedback_tready (axis_feedback_tready)
    );

    // Stage 4: Quantum State Classifier
    tprocessor_feedback_rx #(
        .AXI_TDATA_WIDTH(AXI_TDATA_WIDTH)
    ) u_classifier (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .state_threshold        (cfg_state_threshold),
        .s_axis_feedback_tdata  (axis_feedback_tdata),
        .s_axis_feedback_tvalid (axis_feedback_tvalid),
        .s_axis_feedback_tready (axis_feedback_tready),
        .trigger_correction     (trigger_correction),
        .qubit_state            (qubit_state)
    );

    // Stage 5: Hardware Routing Matrix & Dispatch FSM
    fast_feedback_fsm #(
        .PULSE_ADDR_WIDTH(PULSE_ADDR_WIDTH)
    ) u_fsm (
        .clk                  (clk),
        .rst_n                (rst_n),
        .trigger_correction   (trigger_correction),
        .qubit_state          (qubit_state),
        .lut_pulse_id_ground  (cfg_lut_pulse_id_ground),
        .lut_pulse_id_excited (cfg_lut_pulse_id_excited),
        .cooldown_cycles      (cfg_cooldown_cycles),
        .sg_instruction_valid (sg_instruction_valid),
        .sg_pulse_addr        (sg_pulse_addr),
        .sg_ready             (sg_ready)
    );

    // Stage 6: Signal Generator (SG) Output
    signal_generator #(
        .PULSE_ADDR_WIDTH(PULSE_ADDR_WIDTH),
        .DAC_WIDTH(DAC_WIDTH),
        .PHASE_WIDTH(PHASE_WIDTH)
    ) u_signal_generator (
        .clk                    (clk),
        .rst_n                  (rst_n),
        .sg_instruction_valid   (sg_instruction_valid),
        .sg_pulse_addr          (sg_pulse_addr),
        .sg_ready               (sg_ready),
        .cfg_carrier_phase_inc  (cfg_tx_carrier_phase_inc),
        .cfg_pulse_length       (cfg_tx_pulse_length),
        .dac_data_out           (dac_data_out),
        .dac_valid_out          (dac_valid_out)
    );

endmodule