/* Step 1: DS3231 RTC + 16x2 LCD (FRDM-KL25Z Bare-Metal) */

#include <MKL25Z4.H>
#include <stdio.h>

// ==========================================
// MAPEO DEL LCD (PUERTO C: PTC0 - PTC5)
// ==========================================
#define RS (1 << 0) // PTC0
#define EN (1 << 1) // PTC1
#define D4 (1 << 2) // PTC2
#define D5 (1 << 3) // PTC3
#define D6 (1 << 4) // PTC4
#define D7 (1 << 5) // PTC5

// ==========================================
// CONFIGURACIÓN DEL DS3231 (RTC)
// ==========================================
#define DS3231_ADDR 0x68

void delay_ms(volatile uint32_t t) {
    for (; t > 0; t--) {
        for (volatile int i = 0; i < 3500; i++) __NOP();
    }
}

// ==========================================
// FUNCIONES DEL LCD (4-BIT MODE)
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
    LCD_Write4Bits(0x03);
    delay_ms(5);
    LCD_Write4Bits(0x03);
    delay_ms(1);
    LCD_Write4Bits(0x03);
    delay_ms(1);
    LCD_Write4Bits(0x02);
    delay_ms(1);

    LCD_Send(0x28, 0); // 4-bit, 2 líneas, fuente 5x8
    LCD_Send(0x0C, 0); // Display ON, cursor OFF
    LCD_Send(0x01, 0); // Limpiar pantalla
    delay_ms(5);
    LCD_Send(0x06, 0); // Incremento automático del cursor
}

void LCD_Print(const char *str) {
    while (*str) LCD_Send((uint8_t)*str++, 1);
}

void LCD_Command(uint8_t cmd) {
    LCD_Send(cmd, 0);
}

// ==========================================
// FUNCIONES I2C1 (PTE0 = SDA, PTE1 = SCL)
// ==========================================
void I2C1_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK;
    SIM->SCGC4 |= SIM_SCGC4_I2C1_MASK;
    I2C1->C1 = 0;

    PORTE->PCR[0] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK; // I2C1_SDA
    PORTE->PCR[1] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK; // I2C1_SCL

    I2C1->F = 0x14; // ~100 kHz Standard Mode
    I2C1->C1 = I2C_C1_IICEN_MASK;
}

void I2C_Wait(void) {
    uint32_t timeout = 0;
    while (((I2C1->S & I2C_S_IICIF_MASK) == 0) && (timeout < 50000)) {
        timeout++;
    }
    I2C1->S |= I2C_S_IICIF_MASK;
}

void I2C_Start(void) {
    I2C1->C1 |= I2C_C1_TX_MASK;
    I2C1->C1 |= I2C_C1_MST_MASK;
}

void I2C_Stop(void) {
    I2C1->C1 &= ~I2C_C1_MST_MASK;
    I2C1->C1 &= ~I2C_C1_TX_MASK;
}

void I2C_WriteByte(uint8_t data) {
    I2C1->D = data;
    I2C_Wait();
}

// ==========================================
// CONTROL DS3231 Y CONVERSIÓN BCD
// ==========================================
uint8_t bcdToDec(uint8_t val) { return ((val >> 4) * 10) + (val & 0x0F); }
uint8_t decToBcd(uint8_t val) { return ((val / 10) << 4) | (val % 10); }

void DS3231_ReadTime(uint8_t *hour, uint8_t *min, uint8_t *sec, uint8_t *day, uint8_t *month, uint8_t *year) {
    uint8_t raw_sec, raw_min, raw_hour, raw_dow, raw_day, raw_month, raw_year;

    // 1. Apuntar al registro 0x00 (Segundos)
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x00);
    I2C_Stop();

    for (volatile int i = 0; i < 200; i++) __NOP();

    // 2. Lectura en ráfaga de los 7 registros de tiempo/fecha
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 1); // Modo lectura

    I2C1->C1 &= ~I2C_C1_TX_MASK;   // Modo recepción
    I2C1->C1 &= ~I2C_C1_TXAK_MASK; // Enviar ACK tras cada byte

    (void)I2C1->D; // Lectura dummy para iniciar reloj I2C
    I2C_Wait();

    raw_sec = I2C1->D;
    I2C_Wait();

    raw_min = I2C1->D;
    I2C_Wait();

    raw_hour = I2C1->D;
    I2C_Wait();

    raw_dow = I2C1->D; // Día de la semana (1-7)
    (void)raw_dow;
    I2C_Wait();

    raw_day = I2C1->D;
    I2C_Wait();

    // Preparar NACK antes del penúltimo byte
    I2C1->C1 |= I2C_C1_TXAK_MASK;

    raw_month = I2C1->D;
    I2C_Wait();

    // Enviar STOP antes de leer el último byte
    I2C_Stop();
    raw_year = I2C1->D;

    // 3. Convertir de BCD a Decimal
    *sec   = bcdToDec(raw_sec & 0x7F);
    *min   = bcdToDec(raw_min & 0x7F);
    *hour  = bcdToDec(raw_hour & 0x3F);
    *day   = bcdToDec(raw_day & 0x3F);
    *month = bcdToDec(raw_month & 0x1F);
    *year  = bcdToDec(raw_year);
}

void DS3231_SetTime(uint8_t hour, uint8_t min, uint8_t sec, uint8_t day, uint8_t month, uint8_t year) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x00);

    I2C_WriteByte(decToBcd(sec));
    I2C_WriteByte(decToBcd(min));
    I2C_WriteByte(decToBcd(hour));
    I2C_WriteByte(1); // Día de la semana
    I2C_WriteByte(decToBcd(day));
    I2C_WriteByte(decToBcd(month));
    I2C_WriteByte(decToBcd(year));

    I2C_Stop();
    delay_ms(10);
}

// ==========================================
// PROGRAMA PRINCIPAL
// ==========================================
int main(void) {
    LCD_Init();

    LCD_Command(0x80);
    LCD_Print("Iniciando RTC...");
    delay_ms(500);

    I2C1_Init();

    // Configura fecha/hora inicial: 17:26:00 del 05/12/26
    // (Una vez cargada la hora en el DS3231, puedes comentar esta línea
    // y volver a subir el código para comprobar que la pila mantiene la hora)
    DS3231_SetTime(17, 26, 0, 5, 12, 26);

    char buffer[17];
    uint8_t hour, min, sec, day, month, year;

    while (1) {
        DS3231_ReadTime(&hour, &min, &sec, &day, &month, &year);

        // Línea 1: Fecha
        LCD_Command(0x80);
        sprintf(buffer, "Date: %02d/%02d/%02d  ", day, month, year);
        LCD_Print(buffer);

        // Línea 2: Hora
        LCD_Command(0xC0);
        sprintf(buffer, "Time: %02d:%02d:%02d  ", hour, min, sec);
        LCD_Print(buffer);

        delay_ms(250);
    }
}
