/* Step 6 + Extra Challenge 2: Complete Monitoring Station + BME280/BMP280 Env Data */

#include <MKL25Z4.H>
#include <stdio.h>
#include <stdlib.h>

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
#define BME280_ADDR 0x76 // SDO en GND, CSB en 3.3V

volatile uint8_t alarm_triggered = 0;
uint8_t alarm_enabled = 0;
uint8_t alarm_hour = 0;
uint8_t alarm_min  = 0;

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
    if (cmd == 0x01 || cmd == 0x02) delay_ms(2);
}

// ==========================================
// NÚCLEO I2C1 COMPARTIDO (PTE0 = SDA, PTE1 = SCL)
// ==========================================
void I2C1_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK;
    SIM->SCGC4 |= SIM_SCGC4_I2C1_MASK;

    PORTE->PCR[0] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PORTE->PCR[1] = PORT_PCR_MUX(1) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PTE->PDDR &= ~(1 << 0);
    PTE->PDDR |= (1 << 1);

    for (int i = 0; i < 9; i++) {
        PTE->PCOR = (1 << 1);
        for (volatile int d = 0; d < 100; d++) __NOP();
        PTE->PSOR = (1 << 1);
        for (volatile int d = 0; d < 100; d++) __NOP();
    }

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
        I2C1_Init();
        return 0;
    }
    I2C1->S = I2C_S_IICIF_MASK;
    return 1;
}

static void I2C_WaitIdle(void) {
    uint32_t timeout = 0;
    while ((I2C1->S & I2C_S_BUSY_MASK) && (timeout < 30000)) timeout++;
}

void I2C_Start(void) {
    if (I2C1->S & I2C_S_BUSY_MASK) I2C1_Init();
    I2C1->S = I2C_S_IICIF_MASK;
    I2C1->C1 |= I2C_C1_TX_MASK | I2C_C1_MST_MASK;
}

void I2C_Stop(void) {
    I2C1->C1 &= ~(I2C_C1_MST_MASK | I2C_C1_TX_MASK | I2C_C1_TXAK_MASK);
    I2C_WaitIdle();
}

uint8_t I2C_WriteByte(uint8_t data) {
    I2C1->D = data;
    if (!I2C_Wait()) return 0;
    if (I2C1->S & I2C_S_RXAK_MASK) return 0;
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

    I2C1->C1 |= I2C_C1_RSTA_MASK;
    if (!I2C_WriteByte((dev_addr << 1) | 1)) { I2C_Stop(); return 0; }

    I2C1->C1 &= ~I2C_C1_TX_MASK;

    if (len == 1) I2C1->C1 |= I2C_C1_TXAK_MASK;
    else          I2C1->C1 &= ~I2C_C1_TXAK_MASK;

    uint8_t dummy = I2C1->D;
    (void)dummy;

    for (uint8_t i = 0; i < len; i++) {
        if (!I2C_Wait()) return 0;
        if (i == len - 2) I2C1->C1 |= I2C_C1_TXAK_MASK;
        if (i == len - 1) I2C_Stop();
        data[i] = I2C1->D;
    }
    return 1;
}

uint8_t bcdToDec(uint8_t val) { return ((val >> 4) * 10) + (val & 0x0F); }
uint8_t decToBcd(uint8_t val) { return ((val / 10) << 4) | (val % 10); }

// ==========================================
// FUNCIONES DS3231 (RTC)
// ==========================================
void DS3231_ReadDateTime(uint8_t *hour, uint8_t *min, uint8_t *sec, uint8_t *day, uint8_t *month, uint8_t *year) {
    uint8_t data[7];
    if (I2C_ReadBurst(DS3231_ADDR, 0x00, data, 7)) {
        *sec   = bcdToDec(data[0] & 0x7F);
        *min   = bcdToDec(data[1] & 0x7F);
        *hour  = bcdToDec(data[2] & 0x3F);
        *day   = bcdToDec(data[4] & 0x3F);
        *month = bcdToDec(data[5] & 0x1F);
        *year  = bcdToDec(data[6]);
    }
}

void DS3231_SetTime(uint8_t hour, uint8_t min) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x00);
    I2C_WriteByte(0x00);
    I2C_WriteByte(decToBcd(min));
    I2C_WriteByte(decToBcd(hour));
    I2C_Stop();
    delay_ms(10);
}

void DS3231_SetDate(uint8_t day, uint8_t month, uint8_t year) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x04);
    I2C_WriteByte(decToBcd(day));
    I2C_WriteByte(decToBcd(month));
    I2C_WriteByte(decToBcd(year));
    I2C_Stop();
    delay_ms(10);
}

void DS3231_SetAlarm(uint8_t hour, uint8_t min, uint8_t enabled) {
    I2C_WriteReg(DS3231_ADDR, 0x0E, 0x04);
    delay_ms(5);

    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x07);
    I2C_WriteByte(0x00);
    I2C_WriteByte(decToBcd(min));
    I2C_WriteByte(decToBcd(hour));
    I2C_WriteByte(0x80);
    I2C_Stop();
    delay_ms(5);

    I2C_WriteReg(DS3231_ADDR, 0x0F, 0x00);
    delay_ms(5);

    if (enabled) I2C_WriteReg(DS3231_ADDR, 0x0E, 0x05);
    delay_ms(5);

    PORTD->ISFR = (1 << 4);
    alarm_triggered = 0;
}

// ==========================================
// FUNCIONES BME280 / BMP280 (TEMP + PRESIÓN + HUMEDAD)
// ==========================================
uint16_t bme_dig_T1 = 0;
int16_t  bme_dig_T2 = 0, bme_dig_T3 = 0;

uint16_t bme_dig_P1 = 0;
int16_t  bme_dig_P2 = 0, bme_dig_P3 = 0, bme_dig_P4 = 0, bme_dig_P5 = 0;
int16_t  bme_dig_P6 = 0, bme_dig_P7 = 0, bme_dig_P8 = 0, bme_dig_P9 = 0;

uint8_t  bme_dig_H1 = 0, bme_dig_H3 = 0;
int16_t  bme_dig_H2 = 0, bme_dig_H4 = 0, bme_dig_H5 = 0;
int8_t   bme_dig_H6 = 0;

uint8_t sensor_ok = 0;
uint8_t is_bme280 = 0; // 1 = BME280 (Temp+Pres+Hum), 0 = BMP280 (Temp+Pres)

void BME280_Init(void) {
    delay_ms(50);
    uint8_t chip_id = 0;
    if (!I2C_ReadBurst(BME280_ADDR, 0xD0, &chip_id, 1)) {
        sensor_ok = 0;
        return;
    }

    is_bme280 = (chip_id == 0x60) ? 1 : 0;

    // 1. Leer calibración de Temperatura y Presión (0x88 - 0x9F = 24 bytes)
    uint8_t tp_cal[24];
    if (!I2C_ReadBurst(BME280_ADDR, 0x88, tp_cal, 24)) {
        sensor_ok = 0;
        return;
    }

    bme_dig_T1 = (uint16_t)(((uint16_t)tp_cal[1]  << 8) | tp_cal[0]);
    bme_dig_T2 = (int16_t) (((uint16_t)tp_cal[3]  << 8) | tp_cal[2]);
    bme_dig_T3 = (int16_t) (((uint16_t)tp_cal[5]  << 8) | tp_cal[4]);

    bme_dig_P1 = (uint16_t)(((uint16_t)tp_cal[7]  << 8) | tp_cal[6]);
    bme_dig_P2 = (int16_t) (((uint16_t)tp_cal[9]  << 8) | tp_cal[8]);
    bme_dig_P3 = (int16_t) (((uint16_t)tp_cal[11] << 8) | tp_cal[10]);
    bme_dig_P4 = (int16_t) (((uint16_t)tp_cal[13] << 8) | tp_cal[12]);
    bme_dig_P5 = (int16_t) (((uint16_t)tp_cal[15] << 8) | tp_cal[14]);
    bme_dig_P6 = (int16_t) (((uint16_t)tp_cal[17] << 8) | tp_cal[16]);
    bme_dig_P7 = (int16_t) (((uint16_t)tp_cal[19] << 8) | tp_cal[18]);
    bme_dig_P8 = (int16_t) (((uint16_t)tp_cal[21] << 8) | tp_cal[20]);
    bme_dig_P9 = (int16_t) (((uint16_t)tp_cal[23] << 8) | tp_cal[22]);

    // 2. Si es BME280, leer calibración de Humedad (0xA1 y 0xE1 - 0xE7)
    if (is_bme280) {
        uint8_t h_cal[7];
        I2C_ReadBurst(BME280_ADDR, 0xA1, &bme_dig_H1, 1);
        I2C_ReadBurst(BME280_ADDR, 0xE1, h_cal, 7);

        bme_dig_H2 = (int16_t)(((uint16_t)h_cal[1] << 8) | h_cal[0]);
        bme_dig_H3 = h_cal[2];
        bme_dig_H4 = (int16_t)(((int16_t)(int8_t)h_cal[3] << 4) | (h_cal[4] & 0x0F));
        bme_dig_H5 = (int16_t)(((int16_t)(int8_t)h_cal[5] << 4) | (h_cal[4] >> 4));
        bme_dig_H6 = (int8_t)h_cal[6];

        I2C_WriteReg(BME280_ADDR, 0xF2, 0x01); // ctrl_hum: oversampling x1 (debe escribirse antes de 0xF4)
    }

    I2C_WriteReg(BME280_ADDR, 0xF5, 0x00); // config
    I2C_WriteReg(BME280_ADDR, 0xF4, 0x27); // ctrl_meas: Normal mode, Temp x1, Press x1
    sensor_ok = 1;
    delay_ms(50);
}

// Lee Temperatura (décimas de °C), Presión (décimas de hPa) y Humedad (% entero)
uint8_t BME280_ReadAll(int16_t *temp_x10, uint16_t *press_hpa_x10, uint8_t *hum_pct) {
    if (!sensor_ok) return 0;

    uint8_t raw[8];
    uint8_t len = is_bme280 ? 8 : 6;
    if (!I2C_ReadBurst(BME280_ADDR, 0xF7, raw, len)) return 0;

    int32_t adc_P = ((int32_t)raw[0] << 12) | ((int32_t)raw[1] << 4) | ((int32_t)raw[2] >> 4);
    int32_t adc_T = ((int32_t)raw[3] << 12) | ((int32_t)raw[4] << 4) | ((int32_t)raw[5] >> 4);

    if (adc_T == 0x80000 || adc_T == 0) return 0;

    // 1. Compensación de Temperatura (Bosch Datasheet)
    int32_t var1 = ((((adc_T >> 3) - ((int32_t)bme_dig_T1 << 1))) * ((int32_t)bme_dig_T2)) >> 11;
    int32_t var2 = (((((adc_T >> 4) - ((int32_t)bme_dig_T1)) * ((adc_T >> 4) - ((int32_t)bme_dig_T1))) >> 12) * ((int32_t)bme_dig_T3)) >> 14;
    int32_t t_fine = var1 + var2;
    int32_t T = (t_fine * 5 + 128) >> 8;
    *temp_x10 = (int16_t)(T / 10);

    // 2. Compensación de Presión Atmosférica (Bosch 64-bit)
    if (adc_P != 0x80000) {
        int64_t p_v1 = ((int64_t)t_fine) - 128000;
        int64_t p_v2 = p_v1 * p_v1 * (int64_t)bme_dig_P6;
        p_v2 = p_v2 + ((p_v1 * (int64_t)bme_dig_P5) << 17);
        p_v2 = p_v2 + (((int64_t)bme_dig_P4) << 35);
        p_v1 = ((p_v1 * p_v1 * (int64_t)bme_dig_P3) >> 8) + ((p_v1 * (int64_t)bme_dig_P2) << 12);
        p_v1 = (((((int64_t)1) << 47) + p_v1)) * ((int64_t)bme_dig_P1) >> 33;

        if (p_v1 != 0) {
            int64_t p = 1048576 - adc_P;
            p = (((p << 31) - p_v2) * 3125) / p_v1;
            p_v1 = (((int64_t)bme_dig_P9) * (p >> 13) * (p >> 13)) >> 25;
            p_v2 = (((int64_t)bme_dig_P8) * p) >> 19;
            p = ((p + p_v1 + p_v2) >> 8) + (((int64_t)bme_dig_P7) << 4);
            // p está en Q24.8 Pascales -> dividir entre 2560 da décimas de hPa
            *press_hpa_x10 = (uint16_t)(p / 2560);
        }
    }

    // 3. Compensación de Humedad Relativa (solo BME280)
    if (is_bme280) {
        int32_t adc_H = ((int32_t)raw[6] << 8) | raw[7];
        if (adc_H != 0x8000) {
            int32_t v_x1 = (t_fine - ((int32_t)76800));
            v_x1 = (((((adc_H << 14) - (((int32_t)bme_dig_H4) << 20) - (((int32_t)bme_dig_H5) * v_x1)) +
                      ((int32_t)16384)) >> 15) * (((((((v_x1 * ((int32_t)bme_dig_H6)) >> 10) *
                      (((v_x1 * ((int32_t)bme_dig_H3)) >> 11) + ((int32_t)32768))) >> 10) + ((int32_t)2097152)) *
                      ((int32_t)bme_dig_H2) + 8192) >> 14));
            v_x1 = (v_x1 - (((((v_x1 >> 15) * (v_x1 >> 15)) >> 7) * ((int32_t)bme_dig_H1)) >> 4));
            v_x1 = (v_x1 < 0) ? 0 : v_x1;
            v_x1 = (v_x1 > 419430400) ? 419430400 : v_x1;
            uint32_t H_x1024 = (uint32_t)(v_x1 >> 12);
            *hum_pct = (uint8_t)(H_x1024 / 1024);
        }
    } else {
        *hum_pct = 0;
    }

    return 1;
}

// ==========================================
// FUNCIONES SPI POR SOFTWARE (MAX7219)
// Pines: PTD0 (CS), PTD2 (DIN), PTD3 (CLK)
// Mapeo protoboard: DIG3 (Izq), DIG2, DIG5 (Pin 10), DIG0 (Der)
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
// TECLADO MATRICIAL (Filas PTB0-3, Columnas PTB8-11)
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
                delay_ms(10);
                while (!(PTB->PDIR & (1 << (col + 8))));
                delay_ms(10);
                PTB->PSOR = (1 << row);
                return keymap[row][col];
            }
        }
        PTB->PSOR = (1 << row);
    }
    return 0;
}

// ==========================================
// HARDWARE DE ALARMA (BUZZER PTE2, LED PTE3, INT PTD4)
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
        if (alarm_enabled) alarm_triggered = 1;
    }
}

// ==========================================
// MÁQUINA DE ESTADOS (ESTACIÓN DE MONITOREO)
// ==========================================
typedef enum {
    MODE_NORMAL,
    MODE_CONFIG_TIME,
    MODE_CONFIG_DATE,
    MODE_CONFIG_ALARM,
    MODE_CONFIG_ALARM_EN,
    MODE_ALARM_RINGING
} SystemState;

SystemState current_mode = MODE_NORMAL;
char input_time[5] = "____";
char input_date[7] = "______";
uint8_t input_index = 0;

static uint8_t two_digits(const char *s) { return (uint8_t)((s[0] - '0') * 10 + (s[1] - '0')); }

static uint8_t days_in_month(uint8_t m, uint8_t y) {
    static const uint8_t d[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (m == 2 && (y % 4) == 0) return 29;
    return d[m - 1];
}

static void Show_Message(const char *l1, const char *l2) {
    LCD_Command(0x01);
    LCD_Command(0x80); LCD_Print(l1);
    LCD_Command(0xC0); LCD_Print(l2);
    delay_ms(1000);
    LCD_Command(0x01);
}

static void Go_Normal(uint8_t *last_sec) {
    current_mode = MODE_NORMAL;
    *last_sec = 255;
    LCD_Command(0x01);
}

void Draw_Config_Screen(void) {
    char b[24];
    LCD_Command(0x01);
    LCD_Command(0x80);

    switch (current_mode) {
    case MODE_CONFIG_TIME:
        snprintf(b, sizeof(b), "TIME  %c%c:%c%c", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(b);
        LCD_Command(0xC0); LCD_Print("D=OK B=Esc *=Del");
        break;
    case MODE_CONFIG_DATE:
        snprintf(b, sizeof(b), "DATE  %c%c/%c%c/%c%c", input_date[0], input_date[1], input_date[2], input_date[3], input_date[4], input_date[5]);
        LCD_Print(b);
        LCD_Command(0xC0); LCD_Print("D=OK B=Esc *=Del");
        break;
    case MODE_CONFIG_ALARM:
        snprintf(b, sizeof(b), "ALARM %c%c:%c%c", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(b);
        LCD_Command(0xC0); LCD_Print("D=OK B=Esc *=Del");
        break;
    case MODE_CONFIG_ALARM_EN:
        snprintf(b, sizeof(b), "ALARM %02d:%02d", alarm_hour, alarm_min);
        LCD_Print(b);
        LCD_Command(0xC0); LCD_Print("1=ON 0=OFF B=Esc");
        break;
    default:
        break;
    }
}

// ==========================================
// PROGRAMA PRINCIPAL
// ==========================================
int main(void) {
    delay_ms(100);

    LCD_Init();
    I2C1_Init();
    MAX7219_GPIO_Init();
    MAX7219_Init();
    Keypad_Init();
    GPIO_Alarm_Init();
    BME280_Init();

    LCD_Command(0x80);
    LCD_Print("Monitoring Stn  ");
    LCD_Command(0xC0);
    LCD_Print("A:T B:D C:Al D:En");
    delay_ms(1500);
    LCD_Command(0x01);

    char buffer[24];
    char tbuf[12];
    uint8_t hour = 0, min = 0, sec = 0, day = 1, month = 1, year = 0;
    int16_t temp_x10 = 0;
    uint16_t press_hpa_x10 = 0;
    uint8_t hum_pct = 0;
    uint8_t last_sec = 255;

    DS3231_SetAlarm(0, 0, 0);

    while (1) {
        char key = Keypad_Scan();

        // --- Detección de alarma (interrupción del DS3231) ---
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
                    PORTD->ISFR = (1 << 4);
                    PTE->PCOR = (1 << 2) | (1 << 3);
                    Go_Normal(&last_sec);
                }
                break;

            case MODE_NORMAL:
                DS3231_ReadDateTime(&hour, &min, &sec, &day, &month, &year);

                if (sec != last_sec) {
                    last_sec = sec;
                    BME280_ReadAll(&temp_x10, &press_hpa_x10, &hum_pct);

                    // Fila 1: Fecha y hora "06/12/26 15:52  "
                    LCD_Command(0x80);
                    snprintf(buffer, sizeof(buffer), "%02d/%02d/%02d %02d:%02d  ", day, month, year, hour, min);
                    LCD_Print(buffer);

                    // Fila 2: Alterna cada 3 segundos entre Temp/Alarma y Presión/Humedad
                    LCD_Command(0xC0);
                    if ((sec / 3) % 2 == 0) {
                        int16_t t = temp_x10;
                        snprintf(tbuf, sizeof(tbuf), "%s%d.%d", (t < 0) ? "-" : "", abs(t) / 10, abs(t) % 10);
                        snprintf(buffer, sizeof(buffer), "T:%sC Alm:%-3s     ", tbuf, alarm_enabled ? "ON" : "OFF");
                    } else {
                        if (is_bme280) {
                            snprintf(buffer, sizeof(buffer), "P:%uhPa H:%u%%    ", press_hpa_x10 / 10, hum_pct);
                        } else {
                            snprintf(buffer, sizeof(buffer), "P:%u.%u hPa      ", press_hpa_x10 / 10, press_hpa_x10 % 10);
                        }
                    }
                    buffer[16] = '\0';
                    LCD_Print(buffer);

                    // Display de 7 segmentos HH:MM
                    MAX7219_DisplayTime(hour, min);
                }

                if (key == 'A') {
                    current_mode = MODE_CONFIG_TIME; input_index = 0;
                    sprintf(input_time, "____"); Draw_Config_Screen();
                } else if (key == 'B') {
                    current_mode = MODE_CONFIG_DATE; input_index = 0;
                    sprintf(input_date, "______"); Draw_Config_Screen();
                } else if (key == 'C') {
                    current_mode = MODE_CONFIG_ALARM; input_index = 0;
                    sprintf(input_time, "____"); Draw_Config_Screen();
                } else if (key == 'D') {
                    alarm_enabled = !alarm_enabled;
                    DS3231_SetAlarm(alarm_hour, alarm_min, alarm_enabled);
                    last_sec = 255;
                }
                break;

            case MODE_CONFIG_TIME:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key; Draw_Config_Screen();
                } else if (key == '*' && input_index > 0) {
                    input_time[--input_index] = '_'; Draw_Config_Screen();
                } else if (key == 'D' && input_index == 4) {
                    uint8_t new_h = two_digits(input_time);
                    uint8_t new_m = two_digits(input_time + 2);
                    if (new_h > 23 || new_m > 59) {
                        Show_Message("INVALID TIME", "Try again");
                        input_index = 0; sprintf(input_time, "____"); Draw_Config_Screen();
                    } else {
                        DS3231_SetTime(new_h, new_m);
                        Show_Message("TIME SAVED!", "");
                        Go_Normal(&last_sec);
                    }
                } else if (key == 'B') {
                    Go_Normal(&last_sec);
                }
                break;

            case MODE_CONFIG_DATE:
                if (key >= '0' && key <= '9' && input_index < 6) {
                    input_date[input_index++] = key; Draw_Config_Screen();
                } else if (key == '*' && input_index > 0) {
                    input_date[--input_index] = '_'; Draw_Config_Screen();
                } else if (key == 'D' && input_index == 6) {
                    uint8_t new_D = two_digits(input_date);
                    uint8_t new_M = two_digits(input_date + 2);
                    uint8_t new_Y = two_digits(input_date + 4);
                    if (new_M < 1 || new_M > 12 || new_D < 1 || new_D > days_in_month(new_M, new_Y)) {
                        Show_Message("INVALID DATE", "Try again");
                        input_index = 0; sprintf(input_date, "______"); Draw_Config_Screen();
                    } else {
                        DS3231_SetDate(new_D, new_M, new_Y);
                        Show_Message("DATE SAVED!", "");
                        Go_Normal(&last_sec);
                    }
                } else if (key == 'B') {
                    Go_Normal(&last_sec);
                }
                break;

            case MODE_CONFIG_ALARM:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key; Draw_Config_Screen();
                } else if (key == '*' && input_index > 0) {
                    input_time[--input_index] = '_'; Draw_Config_Screen();
                } else if (key == 'D' && input_index == 4) {
                    uint8_t new_h = two_digits(input_time);
                    uint8_t new_m = two_digits(input_time + 2);
                    if (new_h > 23 || new_m > 59) {
                        Show_Message("INVALID TIME", "Try again");
                        input_index = 0; sprintf(input_time, "____"); Draw_Config_Screen();
                    } else {
                        alarm_hour = new_h; alarm_min = new_m;
                        current_mode = MODE_CONFIG_ALARM_EN;
                        Draw_Config_Screen();
                    }
                } else if (key == 'B') {
                    Go_Normal(&last_sec);
                }
                break;

            case MODE_CONFIG_ALARM_EN:
                if (key == '1' || key == '0') {
                    alarm_enabled = (key == '1') ? 1 : 0;
                    DS3231_SetAlarm(alarm_hour, alarm_min, alarm_enabled);
                    Show_Message("ALARM SAVED!", alarm_enabled ? "Alarm: ON" : "Alarm: OFF");
                    Go_Normal(&last_sec);
                } else if (key == 'B') {
                    Go_Normal(&last_sec);
                }
                break;
        }
        delay_ms(10);
    }
}
