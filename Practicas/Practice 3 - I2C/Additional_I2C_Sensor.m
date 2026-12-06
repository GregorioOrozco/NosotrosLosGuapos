/* Step 6 + Extra Challenge 2 (BME280) + Extra Challenge 4 (INA219 + 0.91" OLED SSD1306) */

#include <MKL25Z4.H>
#include <stdio.h>
#include <stdlib.h>

// ==========================================
// PINES Y DIRECCIONES I2C (BUS COMPARTIDO PTE0/PTE1)
// ==========================================
#define RS (1 << 0) // PTC0
#define EN (1 << 1) // PTC1
#define D4 (1 << 2) // PTC2
#define D5 (1 << 3) // PTC3
#define D6 (1 << 4) // PTC4
#define D7 (1 << 5) // PTC5

#define DS3231_ADDR 0x68 // RTC
#define BME280_ADDR 0x76 // Sensor Ambiental (CSB=3.3V, SDO=GND)
#define INA219_ADDR 0x40 // Sensor de Corriente/Voltaje (A0=GND, A1=GND)
#define OLED_ADDR   0x3C // Pantalla OLED 0.91" 128x32 (SSD1306)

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
// FUNCIONES DEL LCD 16x2 (PUERTO C)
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
    for (int i = 0; i <= 5; i++) PORTC->PCR[i] = PORT_PCR_MUX(1);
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
// NÚCLEO I2C1 COMPARTIDO (4 DISPOSITIVOS)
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
    while (((I2C1->S & I2C_S_IICIF_MASK) == 0) && (timeout < 30000)) timeout++;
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

uint8_t I2C_WriteReg16(uint8_t dev_addr, uint8_t reg, uint16_t val) {
    I2C_Start();
    if (!I2C_WriteByte((dev_addr << 1) | 0)) { I2C_Stop(); return 0; }
    if (!I2C_WriteByte(reg))                 { I2C_Stop(); return 0; }
    if (!I2C_WriteByte((uint8_t)(val >> 8))) { I2C_Stop(); return 0; }
    if (!I2C_WriteByte((uint8_t)(val & 0xFF))) { I2C_Stop(); return 0; }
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
// 1. DS3231 (RTC)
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
// 2. BME280 / BMP280 (AMBIENTAL)
// ==========================================
uint16_t bme_dig_T1 = 0; int16_t bme_dig_T2 = 0, bme_dig_T3 = 0;
uint16_t bme_dig_P1 = 0; int16_t bme_dig_P2 = 0, bme_dig_P3 = 0, bme_dig_P4 = 0, bme_dig_P5 = 0;
int16_t  bme_dig_P6 = 0, bme_dig_P7 = 0, bme_dig_P8 = 0, bme_dig_P9 = 0;
uint8_t  bme_dig_H1 = 0, bme_dig_H3 = 0; int16_t bme_dig_H2 = 0, bme_dig_H4 = 0, bme_dig_H5 = 0; int8_t bme_dig_H6 = 0;
uint8_t  sensor_ok = 0, is_bme280 = 0;

void BME280_Init(void) {
    delay_ms(50);
    uint8_t chip_id = 0;
    if (!I2C_ReadBurst(BME280_ADDR, 0xD0, &chip_id, 1)) { sensor_ok = 0; return; }
    is_bme280 = (chip_id == 0x60) ? 1 : 0;

    uint8_t tp_cal[24];
    if (!I2C_ReadBurst(BME280_ADDR, 0x88, tp_cal, 24)) { sensor_ok = 0; return; }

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

    if (is_bme280) {
        uint8_t h_cal[7];
        I2C_ReadBurst(BME280_ADDR, 0xA1, &bme_dig_H1, 1);
        I2C_ReadBurst(BME280_ADDR, 0xE1, h_cal, 7);
        bme_dig_H2 = (int16_t)(((uint16_t)h_cal[1] << 8) | h_cal[0]);
        bme_dig_H3 = h_cal[2];
        bme_dig_H4 = (int16_t)(((int16_t)(int8_t)h_cal[3] << 4) | (h_cal[4] & 0x0F));
        bme_dig_H5 = (int16_t)(((int16_t)(int8_t)h_cal[5] << 4) | (h_cal[4] >> 4));
        bme_dig_H6 = (int8_t)h_cal[6];
        I2C_WriteReg(BME280_ADDR, 0xF2, 0x01);
    }

    I2C_WriteReg(BME280_ADDR, 0xF5, 0x00);
    I2C_WriteReg(BME280_ADDR, 0xF4, 0x27);
    sensor_ok = 1;
    delay_ms(50);
}

uint8_t BME280_ReadAll(int16_t *temp_x10, uint16_t *press_hpa_x10, uint8_t *hum_pct) {
    if (!sensor_ok) return 0;
    uint8_t raw[8];
    if (!I2C_ReadBurst(BME280_ADDR, 0xF7, raw, is_bme280 ? 8 : 6)) return 0;

    int32_t adc_P = ((int32_t)raw[0] << 12) | ((int32_t)raw[1] << 4) | ((int32_t)raw[2] >> 4);
    int32_t adc_T = ((int32_t)raw[3] << 12) | ((int32_t)raw[4] << 4) | ((int32_t)raw[5] >> 4);
    if (adc_T == 0x80000 || adc_T == 0) return 0;

    int32_t var1 = ((((adc_T >> 3) - ((int32_t)bme_dig_T1 << 1))) * ((int32_t)bme_dig_T2)) >> 11;
    int32_t var2 = (((((adc_T >> 4) - ((int32_t)bme_dig_T1)) * ((adc_T >> 4) - ((int32_t)bme_dig_T1))) >> 12) * ((int32_t)bme_dig_T3)) >> 14;
    int32_t t_fine = var1 + var2;
    int32_t T = (t_fine * 5 + 128) >> 8;
    *temp_x10 = (int16_t)(T / 10);

    if (adc_P != 0x80000) {
        int64_t p_v1 = ((int64_t)t_fine) - 128000;
        int64_t p_v2 = p_v1 * p_v1 * (int64_t)bme_dig_P6;
        p_v2 += ((p_v1 * (int64_t)bme_dig_P5) << 17) + (((int64_t)bme_dig_P4) << 35);
        p_v1 = ((p_v1 * p_v1 * (int64_t)bme_dig_P3) >> 8) + ((p_v1 * (int64_t)bme_dig_P2) << 12);
        p_v1 = (((((int64_t)1) << 47) + p_v1)) * ((int64_t)bme_dig_P1) >> 33;
        if (p_v1 != 0) {
            int64_t p = 1048576 - adc_P;
            p = (((p << 31) - p_v2) * 3125) / p_v1;
            p_v1 = (((int64_t)bme_dig_P9) * (p >> 13) * (p >> 13)) >> 25;
            p_v2 = (((int64_t)bme_dig_P8) * p) >> 19;
            p = ((p + p_v1 + p_v2) >> 8) + (((int64_t)bme_dig_P7) << 4);
            *press_hpa_x10 = (uint16_t)(p / 2560);
        }
    }

    if (is_bme280) {
        int32_t adc_H = ((int32_t)raw[6] << 8) | raw[7];
        if (adc_H != 0x8000) {
            int32_t v_x1 = (t_fine - ((int32_t)76800));
            v_x1 = (((((adc_H << 14) - (((int32_t)bme_dig_H4) << 20) - (((int32_t)bme_dig_H5) * v_x1)) +
                      ((int32_t)16384)) >> 15) * (((((((v_x1 * ((int32_t)bme_dig_H6)) >> 10) *
                      (((v_x1 * ((int32_t)bme_dig_H3)) >> 11) + ((int32_t)32768))) >> 10) + ((int32_t)2097152)) *
                      ((int32_t)bme_dig_H2) + 8192) >> 14));
            v_x1 = (v_x1 - (((((v_x1 >> 15) * (v_x1 >> 15)) >> 7) * ((int32_t)bme_dig_H1)) >> 4));
            if (v_x1 < 0) v_x1 = 0;
            if (v_x1 > 419430400) v_x1 = 419430400;
            *hum_pct = (uint8_t)((v_x1 >> 12) / 1024);
        }
    } else {
        *hum_pct = 0;
    }
    return 1;
}

// ==========================================
// 3. INA219 (SENSOR DE CORRIENTE Y VOLTAJE I2C - 0x40)
// Shunt estándar módulo = 0.1 Ohm (R100)
// Calibración = 4096 (0x1000) -> Current_LSB = 100 uA (0.1 mA)
// ==========================================
uint8_t ina219_ok = 0;

void INA219_Init(void) {
    // Config: 16V range, +/-40mV shunt (400mA max alta resolución), 12-bit continuo
    if (!I2C_WriteReg16(INA219_ADDR, 0x00, 0x019F)) {
        ina219_ok = 0;
        return;
    }
    // Registro de Calibración (0x05) = 4096 -> 1 bit = 0.1 mA
    if (!I2C_WriteReg16(INA219_ADDR, 0x05, 4096)) {
        ina219_ok = 0;
        return;
    }
    ina219_ok = 1;
}

// Lee Voltaje de Bus (mV) y Corriente (décimas de mA: ej. 152 = 15.2 mA)
uint8_t INA219_Read(uint16_t *bus_mv, int16_t *curr_ma_x10) {
    if (!ina219_ok) return 0;
    uint8_t buf[2];

    // Registro 0x02: Bus Voltage (bits 15..3, LSB = 4 mV)
    if (!I2C_ReadBurst(INA219_ADDR, 0x02, buf, 2)) return 0;
    uint16_t raw_bus = ((uint16_t)buf[0] << 8) | buf[1];
    *bus_mv = (uint16_t)((raw_bus >> 3) * 4);

    // Registro 0x04: Current (con Cal=4096, 1 LSB = 0.1 mA)
    if (!I2C_ReadBurst(INA219_ADDR, 0x04, buf, 2)) return 0;
    int16_t raw_curr = (int16_t)(((uint16_t)buf[0] << 8) | buf[1]);
    *curr_ma_x10 = raw_curr;

    return 1;
}

// ==========================================
// 4. OLED 0.91" 128x32 I2C (SSD1306 - 0x3C)
// ==========================================
uint8_t oled_ok = 0;

static const uint8_t font5x7[][5] = {
    {0x00,0x00,0x00,0x00,0x00}, // ' ' (0)
    {0x3E,0x51,0x49,0x45,0x3E}, // '0' (1)
    {0x00,0x42,0x7F,0x40,0x00}, // '1' (2)
    {0x42,0x61,0x51,0x49,0x46}, // '2' (3)
    {0x21,0x41,0x45,0x4B,0x31}, // '3' (4)
    {0x18,0x14,0x12,0x7F,0x10}, // '4' (5)
    {0x27,0x45,0x45,0x45,0x39}, // '5' (6)
    {0x3C,0x4A,0x49,0x49,0x30}, // '6' (7)
    {0x01,0x71,0x09,0x05,0x03}, // '7' (8)
    {0x36,0x49,0x49,0x49,0x36}, // '8' (9)
    {0x06,0x49,0x49,0x29,0x1E}, // '9' (10)
    {0x00,0x60,0x60,0x00,0x00}, // '.' (11)
    {0x00,0x36,0x36,0x00,0x00}, // ':' (12)
    {0x08,0x08,0x08,0x08,0x08}, // '-' (13)
    {0x7E,0x11,0x11,0x11,0x7E}, // 'A' (14)
    {0x7F,0x49,0x49,0x49,0x36}, // 'B' (15)
    {0x3E,0x41,0x41,0x41,0x22}, // 'C' (16)
    {0x7F,0x41,0x41,0x22,0x1C}, // 'D' (17)
    {0x7F,0x49,0x49,0x49,0x41}, // 'E' (18)
    {0x7F,0x09,0x09,0x09,0x01}, // 'F' (19)
    {0x00,0x41,0x7F,0x41,0x00}, // 'I' (20)
    {0x7F,0x02,0x0C,0x02,0x7F}, // 'M' (21)
    {0x7F,0x04,0x08,0x10,0x7F}, // 'N' (22)
    {0x3E,0x41,0x41,0x41,0x3E}, // 'O' (23)
    {0x7F,0x09,0x09,0x09,0x06}, // 'P' (24)
    {0x7F,0x09,0x19,0x29,0x46}, // 'R' (25)
    {0x46,0x49,0x49,0x49,0x31}, // 'S' (26)
    {0x01,0x01,0x7F,0x01,0x01}, // 'T' (27)
    {0x3F,0x40,0x40,0x40,0x3F}, // 'U' (28)
    {0x1F,0x20,0x40,0x20,0x1F}, // 'V' (29)
    {0x7C,0x04,0x18,0x04,0x78}  // 'm' (30)
};

static uint8_t oled_glyph_idx(char c) {
    if (c >= '0' && c <= '9') return (uint8_t)(c - '0' + 1);
    switch (c) {
        case '.': return 11; case ':': return 12; case '-': return 13;
        case 'A': return 14; case 'B': return 15; case 'C': return 16;
        case 'D': return 17; case 'E': return 18; case 'F': return 19;
        case 'I': return 20; case 'M': return 21; case 'N': return 22;
        case 'O': return 23; case 'P': return 24; case 'R': return 25;
        case 'S': return 26; case 'T': return 27; case 'U': return 28;
        case 'V': return 29; case 'm': return 30; default:  return 0;
    }
}

void OLED_Cmd(uint8_t cmd) {
    I2C_WriteReg(OLED_ADDR, 0x00, cmd);
}

void OLED_SetCursor(uint8_t page, uint8_t col) {
    OLED_Cmd(0xB0 | (page & 0x03));
    OLED_Cmd(0x00 | (col & 0x0F));
    OLED_Cmd(0x10 | ((col >> 4) & 0x0F));
}

void OLED_Clear(void) {
    if (!oled_ok) return;
    for (uint8_t page = 0; page < 4; page++) {
        OLED_SetCursor(page, 0);
        I2C_Start();
        if (!I2C_WriteByte((OLED_ADDR << 1) | 0)) { I2C_Stop(); return; }
        I2C_WriteByte(0x40); // Data stream
        for (uint8_t i = 0; i < 128; i++) I2C_WriteByte(0x00);
        I2C_Stop();
    }
}

void OLED_Init(void) {
    if (!I2C_WriteReg(OLED_ADDR, 0x00, 0xAE)) { // Display OFF
        oled_ok = 0;
        return;
    }
    oled_ok = 1;
    OLED_Cmd(0xD5); OLED_Cmd(0x80); // Clock
    OLED_Cmd(0xA8); OLED_Cmd(0x1F); // Multiplex = 31 (128x32)
    OLED_Cmd(0xD3); OLED_Cmd(0x00); // Offset = 0
    OLED_Cmd(0x40);                 // Start line = 0
    OLED_Cmd(0x8D); OLED_Cmd(0x14); // Charge pump ON
    OLED_Cmd(0x20); OLED_Cmd(0x02); // Page addressing mode
    OLED_Cmd(0xA1);                 // Segment remap
    OLED_Cmd(0xC8);                 // COM scan dec
    OLED_Cmd(0xDA); OLED_Cmd(0x02); // COM pins 128x32
    OLED_Cmd(0x81); OLED_Cmd(0x8F); // Contrast
    OLED_Cmd(0xD9); OLED_Cmd(0xF1); // Pre-charge
    OLED_Cmd(0xDB); OLED_Cmd(0x40); // VCOMH
    OLED_Cmd(0xA4);                 // Display RAM
    OLED_Cmd(0xA6);                 // Normal display
    OLED_Cmd(0xAF);                 // Display ON
    OLED_Clear();
}

void OLED_PrintLine(uint8_t page, const char *str) {
    if (!oled_ok) return;
    OLED_SetCursor(page, 0);
    I2C_Start();
    if (!I2C_WriteByte((OLED_ADDR << 1) | 0)) { I2C_Stop(); return; }
    I2C_WriteByte(0x40);

    uint8_t cols = 0;
    while (*str && cols <= 120) {
        uint8_t idx = oled_glyph_idx(*str++);
        for (uint8_t c = 0; c < 5; c++) I2C_WriteByte(font5x7[idx][c]);
        I2C_WriteByte(0x00);
        cols += 6;
    }
    while (cols < 128) {
        I2C_WriteByte(0x00);
        cols++;
    }
    I2C_Stop();
}

void OLED_UpdatePower(uint16_t bus_mv, int16_t curr_ma_x10) {
    if (!oled_ok) return;
    char line[24];
    int16_t c = abs(curr_ma_x10);
    const char *sign = (curr_ma_x10 < 0) ? "-" : "";

    OLED_PrintLine(0, "INA219 POWER MON");
    snprintf(line, sizeof(line), "CURR: %s%d.%d mA", sign, c / 10, c % 10);
    OLED_PrintLine(1, line);
    snprintf(line, sizeof(line), "VOLT: %u.%02u V", bus_mv / 1000, (bus_mv % 1000) / 10);
    OLED_PrintLine(2, line);
    uint32_t mw = ((uint32_t)bus_mv * (uint32_t)c) / 10000;
    snprintf(line, sizeof(line), "PWR : %lu mW", (unsigned long)mw);
    OLED_PrintLine(3, line);
}

// ==========================================
// 5. SPI POR SOFTWARE (MAX7219)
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
// 6. TECLADO MATRICIAL Y ALARMA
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
// MÁQUINA DE ESTADOS PRINCIPAL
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

int main(void) {
    delay_ms(100);

    LCD_Init();
    I2C1_Init();
    MAX7219_GPIO_Init();
    MAX7219_Init();
    Keypad_Init();
    GPIO_Alarm_Init();
    BME280_Init();
    INA219_Init();
    OLED_Init();

    LCD_Command(0x80);
    LCD_Print(ina219_ok ? "INA219+OLED OK! " : "Monitoring Stn  ");
    LCD_Command(0xC0);
    LCD_Print("A:T B:D C:Al D:En");
    delay_ms(1200);
    LCD_Command(0x01);

    char buffer[24];
    char tbuf[12];
    uint8_t hour = 0, min = 0, sec = 0, day = 1, month = 1, year = 0;
    int16_t temp_x10 = 0;
    uint16_t press_hpa_x10 = 0;
    uint8_t hum_pct = 0;
    uint16_t bus_mv = 0;
    int16_t curr_ma_x10 = 0;
    uint8_t last_sec = 255;

    DS3231_SetAlarm(0, 0, 0);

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
                    INA219_Read(&bus_mv, &curr_ma_x10);

                    // Actualizar OLED 0.91" con corriente, voltaje y potencia en vivo
                    OLED_UpdatePower(bus_mv, curr_ma_x10);

                    // LCD Fila 1: Fecha y Hora
                    LCD_Command(0x80);
                    snprintf(buffer, sizeof(buffer), "%02d/%02d/%02d %02d:%02d  ", day, month, year, hour, min);
                    LCD_Print(buffer);

                    // LCD Fila 2: Rota cada 3s entre (Temp/Alm), (Pres/Hum) e (INA219 I/V)
                    LCD_Command(0xC0);
                    uint8_t page = (sec / 3) % 3;
                    if (page == 0) {
                        int16_t t = temp_x10;
                        snprintf(tbuf, sizeof(tbuf), "%s%d.%d", (t < 0) ? "-" : "", abs(t) / 10, abs(t) % 10);
                        snprintf(buffer, sizeof(buffer), "T:%sC Alm:%-3s     ", tbuf, alarm_enabled ? "ON" : "OFF");
                    } else if (page == 1) {
                        if (is_bme280) {
                            snprintf(buffer, sizeof(buffer), "P:%uhPa H:%u%%    ", press_hpa_x10 / 10, hum_pct);
                        } else {
                            snprintf(buffer, sizeof(buffer), "P:%u.%u hPa      ", press_hpa_x10 / 10, press_hpa_x10 % 10);
                        }
                    } else {
                        int16_t c = abs(curr_ma_x10);
                        snprintf(buffer, sizeof(buffer), "I:%d.%dmA V:%u.%uV   ", c / 10, c % 10, bus_mv / 1000, (bus_mv % 1000) / 100);
                    }
                    buffer[16] = '\0';
                    LCD_Print(buffer);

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
