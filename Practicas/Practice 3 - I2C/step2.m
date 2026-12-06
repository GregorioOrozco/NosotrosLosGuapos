/* Step 2: DS3231 RTC + 16x2 LCD + MAX7219 (HH:MM) - Adaptado a montaje actual */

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
// CONFIGURACIÓN DEL DS3231 (RTC I2C1)
// ==========================================
#define DS3231_ADDR 0x68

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
// FUNCIONES I2C1 (DS3231 - PTE0 SDA, PTE1 SCL)
// ==========================================
void I2C1_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK;
    SIM->SCGC4 |= SIM_SCGC4_I2C1_MASK;
    I2C1->C1 = 0;

    PORTE->PCR[0] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PORTE->PCR[1] = PORT_PCR_MUX(6) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;

    I2C1->F = 0x14;
    I2C1->C1 = I2C_C1_IICEN_MASK;
}

void I2C_Wait(void) {
    uint32_t timeout = 0;
    while (((I2C1->S & I2C_S_IICIF_MASK) == 0) && (timeout < 50000)) timeout++;
    I2C1->S |= I2C_S_IICIF_MASK;
}

void I2C_Start(void) {
    I2C1->C1 |= I2C_C1_TX_MASK | I2C_C1_MST_MASK;
}

void I2C_Stop(void) {
    I2C1->C1 &= ~(I2C_C1_MST_MASK | I2C_C1_TX_MASK);
}

void I2C_WriteByte(uint8_t data) {
    I2C1->D = data;
    I2C_Wait();
}

uint8_t bcdToDec(uint8_t val) { return ((val >> 4) * 10) + (val & 0x0F); }
uint8_t decToBcd(uint8_t val) { return ((val / 10) << 4) | (val % 10); }

void DS3231_ReadTime(uint8_t *hour, uint8_t *min, uint8_t *sec, uint8_t *day, uint8_t *month, uint8_t *year) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x00);
    I2C_Stop();

    for (volatile int i = 0; i < 200; i++) __NOP();

    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 1);

    I2C1->C1 &= ~I2C_C1_TX_MASK;
    I2C1->C1 &= ~I2C_C1_TXAK_MASK;

    uint8_t dummy = I2C1->D;
    (void)dummy;
    I2C_Wait();

    *sec   = bcdToDec(I2C1->D & 0x7F); I2C_Wait();
    *min   = bcdToDec(I2C1->D & 0x7F); I2C_Wait();
    *hour  = bcdToDec(I2C1->D & 0x3F); I2C_Wait();
    dummy  = I2C1->D; (void)dummy;     I2C_Wait(); // Día semana
    *day   = bcdToDec(I2C1->D & 0x3F); I2C_Wait();

    I2C1->C1 |= I2C_C1_TXAK_MASK;
    *month = bcdToDec(I2C1->D & 0x1F); I2C_Wait();

    I2C_Stop();
    *year  = bcdToDec(I2C1->D);
}

void DS3231_SetTime(uint8_t hour, uint8_t min, uint8_t sec, uint8_t day, uint8_t month, uint8_t year) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x00);

    I2C_WriteByte(decToBcd(sec));
    I2C_WriteByte(decToBcd(min));
    I2C_WriteByte(decToBcd(hour));
    I2C_WriteByte(1);
    I2C_WriteByte(decToBcd(day));
    I2C_WriteByte(decToBcd(month));
    I2C_WriteByte(decToBcd(year));

    I2C_Stop();
    delay_ms(10);
}

// ==========================================
// FUNCIONES SPI POR SOFTWARE (MAX7219)
// Pines actuales: PTD0 (CS), PTD2 (DIN), PTD3 (CLK)
// Mapeo protoboard: DIG3 (Izq), DIG2, DIG5 (Pin 10), DIG0 (Der)
// ==========================================
void MAX7219_GPIO_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTD_MASK;

    PORTD->PCR[0] = PORT_PCR_MUX(1);
    PORTD->PCR[2] = PORT_PCR_MUX(1);
    PORTD->PCR[3] = PORT_PCR_MUX(1);
    PTD->PDDR |= (1 << 0) | (1 << 2) | (1 << 3);
    PTD->PSOR = (1 << 0);            // CS en alto (reposo)
    PTD->PCOR = (1 << 2) | (1 << 3); // DIN y CLK en bajo
}

static void spi_delay(void) {
    for (volatile int i = 0; i < 20; i++) __NOP();
}

void MAX7219_Write(uint8_t addr, uint8_t data) {
    uint16_t packet = ((uint16_t)addr << 8) | data;

    PTD->PCOR = (1 << 0); // CS LOW
    spi_delay();

    for (int8_t bit = 15; bit >= 0; bit--) {
        PTD->PCOR = (1 << 3); // CLK LOW
        if (packet & (1 << bit)) {
            PTD->PSOR = (1 << 2); // DIN HIGH
        } else {
            PTD->PCOR = (1 << 2); // DIN LOW
        }
        spi_delay();
        PTD->PSOR = (1 << 3); // CLK HIGH
        spi_delay();
    }

    PTD->PCOR = (1 << 3); // CLK LOW
    PTD->PSOR = (1 << 0); // CS HIGH
    spi_delay();
}

void MAX7219_Init(void) {
    MAX7219_Write(0x0C, 0x00); // Reinicio lógico
    MAX7219_Write(0x0F, 0x00); // Desactivar Display Test
    MAX7219_Write(0x09, 0x3F); // Decode Mode Code-B en dígitos 0 al 5
    MAX7219_Write(0x0B, 0x05); // Scan Limit: 6 dígitos (0 a 5) para incluir DIG 5 (Pin 10)
    MAX7219_Write(0x0A, 0x08); // Brillo medio-alto
    MAX7219_Write(0x0C, 0x01); // Encender display

    // Apagar dígitos no usados (DIG 1 = reg 2 [dañado], DIG 4 = reg 5)
    MAX7219_Write(2, 0x0F);
    MAX7219_Write(5, 0x0F);
}

void MAX7219_DisplayTime(uint8_t hour, uint8_t min) {
    uint8_t h_tens  = (hour / 10) % 10;
    uint8_t h_units = hour % 10;
    uint8_t m_tens  = (min / 10) % 10;
    uint8_t m_units = min % 10;

    MAX7219_Write(4, h_tens);         // DIG 3 (Izquierda)
    MAX7219_Write(3, h_units | 0x80); // DIG 2 (Centro-Izq + punto decimal como separador HH.MM)
    MAX7219_Write(6, m_tens);         // DIG 5 (Pin 10 -> Centro-Der)
    MAX7219_Write(1, m_units);        // DIG 0 (Derecha)
}

// ==========================================
// PROGRAMA PRINCIPAL
// ==========================================
int main(void) {
    delay_ms(100);

    // Inicialización de Periféricos
    LCD_Init();
    I2C1_Init();
    MAX7219_GPIO_Init();
    MAX7219_Init();

    LCD_Command(0x80);
    LCD_Print("Iniciando...");
    delay_ms(500);

    // -------------------------------------------------------------
    // DESCOMENTAR SOLO UNA VEZ SI NECESITAS RECONFIGURAR LA HORA:
    // DS3231_SetTime(22, 20, 00, 5, 12, 26);
    // -------------------------------------------------------------

    char buffer[17];
    uint8_t hour, min, sec, day, month, year;

    while (1) {
        // 1. Obtener tiempo del DS3231
        DS3231_ReadTime(&hour, &min, &sec, &day, &month, &year);

        // 2. Actualizar LCD (Fecha y Hora)
        LCD_Command(0x80);
        sprintf(buffer, "Date: %02d/%02d/%02d  ", day, month, year);
        LCD_Print(buffer);

        LCD_Command(0xC0);
        sprintf(buffer, "Time: %02d:%02d:%02d  ", hour, min, sec);
        LCD_Print(buffer);

        // 3. Actualizar Display 7 Segmentos (HH:MM)
        MAX7219_DisplayTime(hour, min);

        delay_ms(250);
    }
}
