/* Part 3 Option A: Sensor Monitoring System (FRDM-KL25Z - Final Working Version) */

#include <MKL25Z4.H>

// MAX7219 Register Definitions
#define DECODE    9
#define INTENSITY 10
#define SCANLIMIT 11
#define SHUTDOWN  12
#define TEST      15

// System Modes
typedef enum {
    MODE_NORMAL = 0,
    MODE_MIN,
    MODE_MAX,
    MODE_THRESHOLD
} SystemMode;

// Global State Variables
volatile uint32_t ms_ticks = 0; // Non-blocking system timer (1 ms)
SystemMode current_mode = MODE_NORMAL;

uint16_t adc_val = 0;
uint16_t min_val = 0;
uint16_t max_val = 0;
uint16_t threshold = 2048; // Default threshold (mid-scale of 12-bit ADC: 0-4095)

// Keypad Input Buffer
char key_buf[5] = {0};
uint8_t key_idx = 0;

// Function Prototypes
void SysTick_init(void);
void GPIO_init(void);
void ADC0_init(void);
void max7219_write(unsigned char command, unsigned char data);
void display_number(uint16_t number, uint8_t leading_zeros);
uint16_t ADC0_read(void);
char keypad_scan_nonblocking(void);
void set_rgb_led(uint8_t red, uint8_t green, uint8_t blue);

// SysTick Interrupt Handler (Runs every 1 ms)
void SysTick_Handler(void) {
    ms_ticks++;
}

int main(void) {
    char key = 0;
    uint32_t last_adc_time = 0;
    uint32_t last_disp_time = 0;
    uint32_t last_btn1_time = 0;
    uint32_t last_btn2_time = 0;
    uint8_t btn1_last_state = 1;
    uint8_t btn2_last_state = 1;

    SysTick_init();
    GPIO_init();
    ADC0_init();

    // Configure MAX7219 Display (Standard Code-B using DIG 0, DIG 5, DIG 2, DIG 3)
    max7219_write(SHUTDOWN, 0);     // Logic reset
    max7219_write(TEST, 0);         // Disable display test mode
    max7219_write(DECODE, 0x3F);    // Enable Code-B decode for digits 0-5
    max7219_write(SCANLIMIT, 5);    // Scan 6 digits (0-5) so DIG 5 (Pin 10) is active
    max7219_write(INTENSITY, 8);    // Brightness
    max7219_write(SHUTDOWN, 1);     // Enable display output

    // Blank unused digits (DIG 1 = reg 2 [damaged pin], DIG 4 = reg 5)
    max7219_write(2, 0x0F);
    max7219_write(5, 0x0F);

    // Startup requirement: Initialize Min and Max with the FIRST ADC reading
    adc_val = ADC0_read();
    min_val = adc_val;
    max_val = adc_val;

    while (1) {
        /* 1. Periodic Non-Blocking ADC Sampling (every 20 ms) */
        if ((ms_ticks - last_adc_time) >= 20) {
            last_adc_time = ms_ticks;
            adc_val = ADC0_read();

            if (adc_val < min_val) min_val = adc_val;
            if (adc_val > max_val) max_val = adc_val;
        }

        /* 2. Non-Blocking Button 1 (PTA1): Cycle System Display Modes */
        uint8_t btn1_curr = (PTA->PDIR & (1 << 1)) ? 1 : 0;
        if (btn1_curr == 0 && btn1_last_state == 1 && (ms_ticks - last_btn1_time) > 150) {
            last_btn1_time = ms_ticks;
            current_mode = (SystemMode)((current_mode + 1) % 4);
            key_idx = 0; // Cancel any incomplete threshold input when leaving mode
        }
        btn1_last_state = btn1_curr;

        /* 3. Non-Blocking Button 2 (PTA2): Reset Min & Max Limits */
        uint8_t btn2_curr = (PTA->PDIR & (1 << 2)) ? 1 : 0;
        if (btn2_curr == 0 && btn2_last_state == 1 && (ms_ticks - last_btn2_time) > 150) {
            last_btn2_time = ms_ticks;
            min_val = adc_val;
            max_val = adc_val;
        }
        btn2_last_state = btn2_curr;

        /* 4. Non-Blocking Keypad Scanning (Threshold Mode) */
        if (current_mode == MODE_THRESHOLD) {
            key = keypad_scan_nonblocking();
            if (key != 0) {
                if (key >= '0' && key <= '9') {
                    if (key_idx < 4) {
                        key_buf[key_idx++] = key;
                        key_buf[key_idx] = '\0';
                    }
                } else if (key == '#') {
                    // Commit ONLY if exactly 4 digits were entered
                    if (key_idx == 4) {
                        uint32_t parsed_val = 0;
                        for (uint8_t i = 0; i < 4; i++) {
                            parsed_val = parsed_val * 10 + (key_buf[i] - '0');
                        }
                        // Cap at 4095 (12-bit ADC max)
                        threshold = (parsed_val > 4095) ? 4095 : (uint16_t)parsed_val;
                        key_idx = 0; // Reset buffer to display confirmed threshold
                    }
                } else if (key == '*') {
                    // Cancel current input and revert to previous threshold
                    key_idx = 0;
                }
            }
        }

        /* 5. Periodic Display & RGB LED Update (every 100 ms) */
        if ((ms_ticks - last_disp_time) >= 100) {
            last_disp_time = ms_ticks;

            switch (current_mode) {
                case MODE_NORMAL:
                    display_number(adc_val, 0);
                    // OFF below threshold, RED when >= threshold
                    if (adc_val >= threshold) {
                        set_rgb_led(1, 0, 0); // Red
                    } else {
                        set_rgb_led(0, 0, 0); // Off
                    }
                    break;

                case MODE_MIN:
                    display_number(min_val, 0);
                    set_rgb_led(0, 0, 1); // Blue LED
                    break;

                case MODE_MAX:
                    display_number(max_val, 0);
                    set_rgb_led(0, 1, 0); // Green LED
                    break;

                case MODE_THRESHOLD:
                    set_rgb_led(1, 1, 0); // Yellow LED (Red + Green)
                    if (key_idx > 0) {
                        uint16_t temp = 0;
                        for (uint8_t i = 0; i < key_idx; i++) {
                            temp = temp * 10 + (key_buf[i] - '0');
                        }
                        display_number(temp, 1); // Show leading zeros while typing
                    } else {
                        display_number(threshold, 1); // Show 4-digit active threshold
                    }
                    break;
            }
        }
    }
}

/* --- Hardware Initialization Routines --- */

void SysTick_init(void) {
    // Default core clock on KL25Z is ~20.97 MHz -> 20971 ticks = 1 ms
    SysTick->LOAD = 20971 - 1;
    SysTick->VAL = 0;
    SysTick->CTRL = SysTick_CTRL_CLKSOURCE_Msk |
                    SysTick_CTRL_TICKINT_Msk   |
                    SysTick_CTRL_ENABLE_Msk;
}

void GPIO_init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTA_MASK | SIM_SCGC5_PORTB_MASK |
                  SIM_SCGC5_PORTC_MASK | SIM_SCGC5_PORTD_MASK |
                  SIM_SCGC5_PORTE_MASK;

    /* Push Buttons (PTA1, PTA2 with Internal Pull-Ups) */
    PORTA->PCR[1] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PORTA->PCR[2] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PTA->PDDR &= ~((1 << 1) | (1 << 2));

    /* Keypad Rows (PTC0-PTC3 Outputs, HIGH) */
    for (int i = 0; i < 4; i++) {
        PORTC->PCR[i] = PORT_PCR_MUX(1);
    }
    PTC->PDDR |= 0x0F;
    PTC->PSOR = 0x0F;

    /* Keypad Columns (PTC4-PTC7 Inputs with Internal Pull-Ups) */
    for (int i = 4; i < 8; i++) {
        PORTC->PCR[i] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    }
    PTC->PDDR &= ~0xF0;

    /* Onboard RGB LEDs: Red (PTB18), Green (PTB19), Blue (PTD1) */
    PORTB->PCR[18] = PORT_PCR_MUX(1);
    PORTB->PCR[19] = PORT_PCR_MUX(1);
    PTB->PDDR |= (1 << 18) | (1 << 19);
    PTB->PSOR = (1 << 18) | (1 << 19); // Active LOW -> High = Off

    PORTD->PCR[1] = PORT_PCR_MUX(1);
    PTD->PDDR |= (1 << 1);
    PTD->PSOR = (1 << 1); // Active LOW -> High = Off

    /* MAX7219 Bit-Banged SPI Pins: PTD0 (CS), PTD2 (DIN), PTD3 (CLK) */
    PORTD->PCR[0] = PORT_PCR_MUX(1);
    PORTD->PCR[2] = PORT_PCR_MUX(1);
    PORTD->PCR[3] = PORT_PCR_MUX(1);
    PTD->PDDR |= (1 << 0) | (1 << 2) | (1 << 3);
    PTD->PSOR = (1 << 0);            // CS Idle HIGH
    PTD->PCOR = (1 << 2) | (1 << 3); // DIN & CLK Idle LOW

    /* Analog Input Pin (PTE20 - ADC0_SE0) */
    PORTE->PCR[20] = PORT_PCR_MUX(0);
}

void ADC0_init(void) {
    SIM->SCGC6 |= SIM_SCGC6_ADC0_MASK;

    ADC0->CFG1 = ADC_CFG1_MODE(1) |    // 12-bit mode (0 - 4095)
                 ADC_CFG1_ADICLK(0) |
                 ADC_CFG1_ADIV(1);

    ADC0->SC3 = 0;
}

/* --- Drivers --- */

uint16_t ADC0_read(void) {
    ADC0->SC1[0] = 0; // Channel 0 (PTE20)
    while (!(ADC0->SC1[0] & ADC_SC1_COCO_MASK));
    return ADC0->R[0];
}

char keypad_scan_nonblocking(void) {
    static char last_key = 0;
    static uint32_t last_debounce_time = 0;

    const char keymap[4][4] = {
        {'1', '2', '3', 'A'},
        {'4', '5', '6', 'B'},
        {'7', '8', '9', 'C'},
        {'*', '0', '#', 'D'}
    };

    char detected_key = 0;

    for (uint8_t r = 0; r < 4; r++) {
        PTC->PSOR = 0x0F;
        PTC->PCOR = (1 << r);
        for (volatile int d = 0; d < 20; d++) __NOP();

        uint32_t cols = (PTC->PDIR >> 4) & 0x0F;
        if (cols != 0x0F) {
            for (uint8_t c = 0; c < 4; c++) {
                if (!(cols & (1 << c))) {
                    detected_key = keymap[r][c];
                    break;
                }
            }
        }
        if (detected_key != 0) break;
    }

    PTC->PSOR = 0x0F;

    if (detected_key != last_key) {
        if ((ms_ticks - last_debounce_time) > 30) {
            last_debounce_time = ms_ticks;
            last_key = detected_key;
            if (detected_key != 0) {
                return detected_key;
            }
        }
    }

    return 0;
}

void set_rgb_led(uint8_t red, uint8_t green, uint8_t blue) {
    if (red)   PTB->PCOR = (1 << 18); else PTB->PSOR = (1 << 18);
    if (green) PTB->PCOR = (1 << 19); else PTB->PSOR = (1 << 19);
    if (blue)  PTD->PCOR = (1 << 1);  else PTD->PSOR = (1 << 1);
}

static void spi_delay(void) {
    for (volatile int i = 0; i < 20; i++) __NOP();
}

void max7219_write(unsigned char command, unsigned char data) {
    uint16_t packet = ((uint16_t)command << 8) | data;

    PTD->PCOR = (1 << 0);
    spi_delay();

    for (int8_t bit = 15; bit >= 0; bit--) {
        PTD->PCOR = (1 << 3);
        if (packet & (1 << bit)) {
            PTD->PSOR = (1 << 2);
        } else {
            PTD->PCOR = (1 << 2);
        }
        spi_delay();
        PTD->PSOR = (1 << 3);
        spi_delay();
    }

    PTD->PCOR = (1 << 3);
    PTD->PSOR = (1 << 0);
    spi_delay();
}

void display_number(uint16_t number, uint8_t leading_zeros) {
    if (number > 9999) number = 9999;

    uint8_t d1 = number % 10;          // Units     -> DIG 0 (Reg 1, Pin 2)
    uint8_t d2 = (number / 10) % 10;   // Tens      -> DIG 5 (Reg 6, Pin 10)
    uint8_t d3 = (number / 100) % 10;  // Hundreds  -> DIG 2 (Reg 3, Pin 6)
    uint8_t d4 = (number / 1000) % 10; // Thousands -> DIG 3 (Reg 4, Pin 7)

    max7219_write(1, d1);
    if (leading_zeros) {
        max7219_write(6, d2);
        max7219_write(3, d3);
        max7219_write(4, d4);
    } else {
        max7219_write(6, (number >= 10)   ? d2 : 0x0F);
        max7219_write(3, (number >= 100)  ? d3 : 0x0F);
        max7219_write(4, (number >= 1000) ? d4 : 0x0F);
    }
}
