/* Step 5: DS3231 RTC + BME280/BMP280 Temp Sensor (Bus I2C1 Auto-Detect & Bus Recovery) */

#include <MKL25Z4.H>
#include <stdio.h>

// ==========================================
// PINES Y DEFINICIONES
// ==========================================
#define RS (1 << 0) // PTC0
#define EN (1 << 1) // PTC1
#define D4 (1 << 2) // PTC2
#define D5 (1 << 3) // PTC3
#define D6 (1 << 4) // PTC4
#define D7 (1 << 5) // PTC5

#define DS3231_ADDR 0x68
uint8_t bme280_addr = 0x76; // Se autodetecta (0x76 o 0x77) al iniciar

volatile uint8_t alarm_triggered = 0;

void delay_ms(volatile uint32_t t) {
    for (; t > 0; t--) {
        for (volatile int i = 0; i < 3500; i++) __NOP();
    }
}

// ==========================================
// FUNCIONES DEL LCD (PUERTO C)
// ==========================================
void LCD_Pulse(void) {
    PTC->PSOR = EN;
    for (volatile int i = 0; i < 150; i++) __NOP();
    PTC->PCOR = EN;
    for (volatile int i = 0; i < 150; i++) __NOP();
}

void LCD_Write4Bits(uint8_t nibble) {
    PTC->PCOR = D4 | D5 | D6 | D7;
    if (nibble & 0x01) PTC->PSOR = D4;
    if (nibble & 0x02) PTC->PSOR = D5;
    if (nibble & 0x04) PTC->PSOR = D6;
    if (nibble & 0x08) PTC->PSOR = D7;
    LCD_Pulse();
}

void LCD_Send(uint8_t value, uint8_t mode) {
    if (mode) PTC->PSOR = RS;
    else      PTC->PCOR = RS;

    LCD_Write4Bits(value >> 4);
    LCD_Write4Bits(value & 0x0F);
    delay_ms(2);
}

void LCD_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTC_MASK;
    for (int i = 0; i <= 5; i++) {
        PORTC->PCR[i] = PORT_PCR_MUX(1);
    }
    PTC->PDDR |= (RS | EN | D4 | D5 | D6 | D7);
    PTC->PCOR = (RS | EN | D4 | D5 | D6 | D7);

    delay_ms(50);
    LCD_Write4Bits(0x03); delay_ms(5);
    LCD_Write4Bits(0x03); delay_ms(1);
    LCD_Write4Bits(0x03); delay_ms(1);
    LCD_Write4Bits(0x02); delay_ms(1);

    LCD_Send(0x28, 0);
    LCD_Send(0x0C, 0);
    LCD_Send(0x01, 0);
    delay_ms(5);
    LCD_Send(0x06, 0);
}

void LCD_Print(const char *str) {
    while (*str) LCD_Send((uint8_t)*str++, 1);
}

void LCD_Command(uint8_t cmd) {
    LCD_Send(cmd, 0);
}

// ==========================================
// NÚCLEO I2C1 CON RECUPERACIÓN DE BUS (PTE0 = SDA, PTE1 = SCL)
// ==========================================
void I2C1_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK;
    SIM->SCGC4 |= SIM_SCGC4_I2C1_MASK;

    // 1. Destrabar el bus I2C enviando 9 pulsos de reloj manuales en SCL (PTE1)
    PORTE->PCR[0] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PORTE->PCR[1] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PTE->PDDR &= ~(1 << 0); // SDA entrada
    PTE->PDDR |= (1 << 1);  // SCL salida

    for (int i = 0; i < 9; i++) {
        PTE->PCOR = (1 << 1);
        for (volatile int d = 0; d < 100; d++) __NOP();
        PTE->PSOR = (1 << 1);
        for (volatile int d = 0; d < 100; d++) __NOP();
    }

    // 2. Configurar periférico hardware I2C1
    I2C1->C1 = 0;
    I2C1->S = I2C_S_IICIF_MASK | I2C_S_ARBL_MASK;
    PORTE->PCR[0] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PORTE->PCR[1] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;

    I2C1->F = 0x14;
    I2C1->C1 = I2C_C1_IICEN_MASK;
}

uint8_t I2C_Wait(void) {
    uint32_t timeout = 0;
    while (((I2C1->S & I2C_S_IICIF_MASK) == 0) && (timeout < 30000)) {
        timeout++;
    }
    if (timeout >= 30000) {
        I2C1_Init(); // Si el bus se traba, reiniciarlo automáticamente
        return 0;
    }
    I2C1->S = I2C_S_IICIF_MASK;
    return 1;
}

void I2C_Start(void) {
    if (I2C1->S & I2C_S_BUSY_MASK) {
        I2C1_Init();
    }
    I2C1->C1 |= I2C_C1_TX_MASK | I2C_C1_MST_MASK;
}

void I2C_Stop(void) {
    I2C1->C1 &= ~(I2C_C1_MST_MASK | I2C_C1_TX_MASK | I2C_C1_TXAK_MASK);
    for (volatile int i = 0; i < 150; i++) __NOP();
}

uint8_t I2C_WriteByte(uint8_t data) {
    I2C1->D = data;
    if (!I2C_Wait()) return 0;
    if (I2C1->S & I2C_S_RXAK_MASK) return 0; // No hubo ACK del esclavo
    return 1;
}

uint8_t I2C_WriteReg(uint8_t dev_addr, uint8_t reg, uint8_t val) {
    I2C_Start();
    if (!I2C_WriteByte((dev_addr << 1) | 0)) { I2C_Stop(); return 0; }
    if (!I2C_WriteByte(reg))                 { I2C_Stop(); return 0; }
    if (!I2C_WriteByte(val))                 { I2C_Stop(); return 0; }
    I2C_Stop();
    return 1;
}

uint8_t I2C_ReadBurst(uint8_t dev_addr, uint8_t reg, uint8_t *data, uint8_t len) {
    I2C_Start();
    if (!I2C_WriteByte((dev_addr << 1) | 0)) { I2C_Stop(); return 0; }
    if (!I2C_WriteByte(reg))                 { I2C_Stop(); return 0; }

    I2C1->C1 |= I2C_C1_RSTA_MASK; // Repeated Start
    if (!I2C_WriteByte((dev_addr << 1) | 1)) { I2C_Stop(); return 0; }

    I2C1->C1 &= ~I2C_C1_TX_MASK; // Modo RX

    if (len == 1) I2C1->C1 |= I2C_C1_TXAK_MASK;
    else          I2C1->C1 &= ~I2C_C1_TXAK_MASK;

    uint8_t dummy = I2C1->D;
    (void)dummy;

    for (uint8_t i = 0; i < len; i++) {
        if (!I2C_Wait()) return 0;
        if (i == len - 2) I2C1->C1 |= I2C_C1_TXAK_MASK; // NACK antes del último byte
        if (i == len - 1) I2C_Stop();                   // STOP antes de leer el último
        data[i] = I2C1->D;
    }
    return 1;
}

uint8_t bcdToDec(uint8_t val) { return ((val >> 4) * 10) + (val & 0x0F); }
uint8_t decToBcd(uint8_t val) { return ((val / 10) << 4) | (val % 10); }

// ==========================================
// FUNCIONES DS3231 (RTC)
// ==========================================
void DS3231_ReadTime(uint8_t *hour, uint8_t *min, uint8_t *sec) {
    uint8_t data[3];
    if (I2C_ReadBurst(DS3231_ADDR, 0x00, data, 3)) {
        *sec  = bcdToDec(data[0] & 0x7F);
        *min  = bcdToDec(data[1] & 0x7F);
        *hour = bcdToDec(data[2] & 0x3F);
    }
}

void DS3231_SetTime(uint8_t hour, uint8_t min) {
    I2C_WriteReg(DS3231_ADDR, 0x00, 0x00);
    I2C_WriteReg(DS3231_ADDR, 0x01, decToBcd(min));
    I2C_WriteReg(DS3231_ADDR, 0x02, decToBcd(hour));
    delay_ms(10);
}

void DS3231_SetAlarm(uint8_t hour, uint8_t min) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x07);
    I2C_WriteByte(0x00);
    I2C_WriteByte(decToBcd(min));
    I2C_WriteByte(decToBcd(hour));
    I2C_WriteByte(0x80);
    I2C_Stop();
    delay_ms(2);

    I2C_WriteReg(DS3231_ADDR, 0x0E, 0x05);
    delay_ms(2);
    I2C_WriteReg(DS3231_ADDR, 0x0F, 0x00);
}

// ==========================================
// FUNCIONES BME280 / BMP280 (AUTODETECCIÓN 0x76 / 0x77)
// ==========================================
uint16_t bme_dig_T1 = 0;
int16_t bme_dig_T2 = 0, bme_dig_T3 = 0;
uint8_t sensor_ok = 0;

void BME280_Init(void) {
    delay_ms(50);
    uint8_t chip_id = 0;

    // Probar primero 0x76 y luego 0x77 leyendo registro ID (0xD0)
    if (I2C_ReadBurst(0x76, 0xD0, &chip_id, 1) && (chip_id == 0x60 || chip_id == 0x58)) {
        bme280_addr = 0x76;
        sensor_ok = 1;
    } else if (I2C_ReadBurst(0x77, 0xD0, &chip_id, 1) && (chip_id == 0x60 || chip_id == 0x58)) {
        bme280_addr = 0x77;
        sensor_ok = 1;
    } else {
        sensor_ok = 0;
        return;
    }

    uint8_t calib[6];
    if (!I2C_ReadBurst(bme280_addr, 0x88, calib, 6)) {
        sensor_ok = 0;
        return;
    }

    bme_dig_T1 = ((uint16_t)calib[1] << 8) | calib[0];
    bme_dig_T2 = (int16_t)(((uint16_t)calib[3] << 8) | calib[2]);
    bme_dig_T3 = (int16_t)(((uint16_t)calib[5] << 8) | calib[4]);

    if (chip_id == 0x60) {
        I2C_WriteReg(bme280_addr, 0xF2, 0x01); // Solo BME280 tiene control de humedad
    }
    I2C_WriteReg(bme280_addr, 0xF5, 0x00);
    I2C_WriteReg(bme280_addr, 0xF4, 0x27); // Normal mode, oversampling x1
    delay_ms(50);
}

void BME280_ReadTemp(int16_t *temp_int, uint8_t *temp_frac) {
    if (!sensor_ok) {
        *temp_int = 0;
        *temp_frac = 0;
        return;
    }

    uint8_t data[3];
    if (!I2C_ReadBurst(bme280_addr, 0xFA, data, 3)) {
        *temp_int = 0;
        *temp_frac = 0;
        return;
    }

    int32_t adc_T = ((int32_t)data[0] << 12) | ((int32_t)data[1] << 4) | ((int32_t)data[2] >> 4);

    if (adc_T == 0x80000 || adc_T == 0) {
        *temp_int = 0;
        *temp_frac = 0;
        return;
    }

    int32_t var1 = ((((adc_T >> 3) - ((int32_t)bme_dig_T1 << 1))) * ((int32_t)bme_dig_T2)) >> 11;
    int32_t var2 = (((((adc_T >> 4) - ((int32_t)bme_dig_T1)) * ((adc_T >> 4) - ((int32_t)bme_dig_T1))) >> 12) * ((int32_t)bme_dig_T3)) >> 14;
    int32_t t_fine = var1 + var2;
    int32_t T = (t_fine * 5 + 128) >> 8;

    *temp_int = (int16_t)(T / 100);
    int32_t frac = T % 100;
    if (frac < 0) frac = -frac;
    *temp_frac = (uint8_t)frac;
}

// ==========================================
// FUNCIONES SPI POR SOFTWARE (MAX7219)
// ==========================================
void MAX7219_GPIO_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTD_MASK;
    PORTD->PCR[0] = PORT_PCR_MUX(1);
    PORTD->PCR[2] = PORT_PCR_MUX(1);
    PORTD->PCR[3] = PORT_PCR_MUX(1);
    PTD->PDDR |= (1 << 0) | (1 << 2) | (1 << 3);
    PTD->PSOR = (1 << 0);
    PTD->PCOR = (1 << 2) | (1 << 3);
}

static void spi_delay(void) {
    for (volatile int i = 0; i < 20; i++) __NOP();
}

void MAX7219_Write(uint8_t addr, uint8_t data) {
    uint16_t packet = ((uint16_t)addr << 8) | data;

    PTD->PCOR = (1 << 0);
    spi_delay();

    for (int8_t bit = 15; bit >= 0; bit--) {
        PTD->PCOR = (1 << 3);
        if (packet & (1 << bit)) PTD->PSOR = (1 << 2);
        else                     PTD->PCOR = (1 << 2);
        spi_delay();
        PTD->PSOR = (1 << 3);
        spi_delay();
    }

    PTD->PCOR = (1 << 3);
    PTD->PSOR = (1 << 0);
    spi_delay();
}

void MAX7219_Init(void) {
    MAX7219_Write(0x0C, 0x00);
    MAX7219_Write(0x0F, 0x00);
    MAX7219_Write(0x09, 0x3F);
    MAX7219_Write(0x0B, 0x05);
    MAX7219_Write(0x0A, 0x08);
    MAX7219_Write(0x0C, 0x01);

    MAX7219_Write(2, 0x0F);
    MAX7219_Write(5, 0x0F);
}

void MAX7219_DisplayTime(uint8_t hour, uint8_t min) {
    MAX7219_Write(4, (hour / 10) % 10);
    MAX7219_Write(3, (hour % 10) | 0x80);
    MAX7219_Write(6, (min / 10) % 10);
    MAX7219_Write(1, min % 10);
}

// ==========================================
// TECLADO MATRICIAL (PUERTO B)
// ==========================================
const char keymap[4][4] = {
    {'1', '2', '3', 'A'},
    {'4', '5', '6', 'B'},
    {'7', '8', '9', 'C'},
    {'*', '0', '#', 'D'}
};

void Keypad_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTB_MASK;
    for (int i = 0; i <= 3; i++) {
        PORTB->PCR[i] = PORT_PCR_MUX(1);
        PTB->PDDR |= (1 << i);
        PTB->PSOR = (1 << i);
    }
    for (int i = 8; i <= 11; i++) {
        PORTB->PCR[i] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
        PTB->PDDR &= ~(1 << i);
    }
}

char Keypad_Scan(void) {
    for (int row = 0; row < 4; row++) {
        PTB->PCOR = (1 << row);
        delay_ms(2);
        for (int col = 0; col < 4; col++) {
            if (!(PTB->PDIR & (1 << (col + 8)))) {
                while (!(PTB->PDIR & (1 << (col + 8))));
                delay_ms(15);
                PTB->PSOR = (1 << row);
                return keymap[row][col];
            }
        }
        PTB->PSOR = (1 << row);
    }
    return 0;
}

// ==========================================
// ALARMA E INTERRUPCIÓN (PTD4, PTE2, PTE3)
// ==========================================
void GPIO_Alarm_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK | SIM_SCGC5_PORTD_MASK;
    PORTE->PCR[2] = PORT_PCR_MUX(1);
    PORTE->PCR[3] = PORT_PCR_MUX(1);
    PTE->PDDR |= (1 << 2) | (1 << 3);
    PTE->PCOR = (1 << 2) | (1 << 3);

    PORTD->PCR[4] = PORT_PCR_MUX(1) | PORT_PCR_IRQC(0x0A) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PTD->PDDR &= ~(1 << 4);
    PORTD->ISFR = (1 << 4);
    NVIC_ClearPendingIRQ(PORTD_IRQn);
    NVIC_EnableIRQ(PORTD_IRQn);
}

void PORTD_IRQHandler(void) {
    if (PORTD->ISFR & (1 << 4)) {
        PORTD->ISFR = (1 << 4);
        alarm_triggered = 1;
    }
}

// ==========================================
// PROGRAMA PRINCIPAL
// ==========================================
typedef enum { MODE_NORMAL, MODE_CONFIG_TIME, MODE_CONFIG_ALARM, MODE_ALARM_RINGING } SystemState;
SystemState current_mode = MODE_NORMAL;
char input_time[5] = "0000";
uint8_t input_index = 0;

void Draw_Config_Screen(void) {
    char lcd_buf[17];
    LCD_Command(0x01);
    delay_ms(2);

    if (current_mode == MODE_CONFIG_TIME) {
        LCD_Command(0x80); LCD_Print("SET TIME HH:MM  ");
        LCD_Command(0xC0); sprintf(lcd_buf, "-> %c%c:%c%c [D/B] ", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(lcd_buf);
    } else if (current_mode == MODE_CONFIG_ALARM) {
        LCD_Command(0x80); LCD_Print("ALARM SET HH:MM ");
        LCD_Command(0xC0); sprintf(lcd_buf, "-> %c%c:%c%c [D/B] ", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(lcd_buf);
    }
}

int main(void) {
    delay_ms(100);

    LCD_Init();
    I2C1_Init();
    MAX7219_GPIO_Init();
    MAX7219_Init();
    Keypad_Init();
    GPIO_Alarm_Init();
    BME280_Init();

    I2C_WriteReg(DS3231_ADDR, 0x0F, 0x00);
    alarm_triggered = 0;

    LCD_Command(0x80);
    if (sensor_ok) LCD_Print("BME280 OK!      ");
    else           LCD_Print("NO SENSOR I2C   ");
    delay_ms(800);
    LCD_Command(0x01);

    char buffer[17];
    uint8_t hour = 0, min = 0, sec = 0;
    int16_t temp_int = 0;
    uint8_t temp_frac = 0;
    uint8_t last_sec = 255;

    while (1) {
        char key = Keypad_Scan();

        if (alarm_triggered && current_mode != MODE_ALARM_RINGING) {
            current_mode = MODE_ALARM_RINGING;
            LCD_Command(0x01);
            LCD_Command(0x80); LCD_Print("*** ALARM ***   ");
            LCD_Command(0xC0); LCD_Print("Press # to stop ");
            PTE->PSOR = (1 << 2) | (1 << 3);
        }

        switch (current_mode) {
            case MODE_ALARM_RINGING:
                if (key == '#') {
                    alarm_triggered = 0;
                    I2C_WriteReg(DS3231_ADDR, 0x0F, 0x00);
                    PTE->PCOR = (1 << 2) | (1 << 3);
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01);
                }
                break;

            case MODE_NORMAL:
                DS3231_ReadTime(&hour, &min, &sec);
                if (sec != last_sec) {
                    last_sec = sec;
                    BME280_ReadTemp(&temp_int, &temp_frac);

                    LCD_Command(0x80);
                    sprintf(buffer, "Time: %02d:%02d:%02d  ", hour, min, sec);
                    LCD_Print(buffer);

                    LCD_Command(0xC0);
                    sprintf(buffer, "Temp: %d.%02d C   ", temp_int, temp_frac);
                    LCD_Print(buffer);

                    MAX7219_DisplayTime(hour, min);
                }

                if (key == 'A') {
                    current_mode = MODE_CONFIG_TIME;
                    input_index = 0;
                    sprintf(input_time, "0000");
                    Draw_Config_Screen();
                } else if (key == 'C') {
                    current_mode = MODE_CONFIG_ALARM;
                    input_index = 0;
                    sprintf(input_time, "0000");
                    Draw_Config_Screen();
                }
                break;

            case MODE_CONFIG_ALARM:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key;
                    Draw_Config_Screen();
                } else if (key == 'D' && input_index == 4) {
                    uint8_t new_h = (input_time[0] - '0') * 10 + (input_time[1] - '0');
                    uint8_t new_m = (input_time[2] - '0') * 10 + (input_time[3] - '0');
                    if (new_h > 23) new_h = 23;
                    if (new_m > 59) new_m = 59;

                    DS3231_SetAlarm(new_h, new_m);
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01); LCD_Command(0x80); LCD_Print("ALARM SAVED!    ");
                    delay_ms(800); LCD_Command(0x01);
                } else if (key == 'B') {
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01);
                }
                break;

            case MODE_CONFIG_TIME:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key;
                    Draw_Config_Screen();
                } else if (key == 'D' && input_index == 4) {
                    uint8_t new_h = (input_time[0] - '0') * 10 + (input_time[1] - '0');
                    uint8_t new_m = (input_time[2] - '0') * 10 + (input_time[3] - '0');
                    if (new_h > 23) new_h = 23;
                    if (new_m > 59) new_m = 59;

                    DS3231_SetTime(new_h, new_m);
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01); LCD_Command(0x80); LCD_Print("TIME SAVED!     ");
                    delay_ms(800); LCD_Command(0x01);
                } else if (key == 'B') {
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01);
                }
                break;
        }
        delay_ms(10);
    }
}
