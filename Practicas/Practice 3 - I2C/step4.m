/* Step 4: DS3231 RTC + LCD + MAX7219 + Keypad + Hardware Alarm Interrupt (PTD4) */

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

volatile uint8_t alarm_triggered = 0; // Bandera activada por interrupción hardware PTD4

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

void I2C_Start(void) { I2C1->C1 |= I2C_C1_TX_MASK | I2C_C1_MST_MASK; }
void I2C_Stop(void)  { I2C1->C1 &= ~(I2C_C1_MST_MASK | I2C_C1_TX_MASK); }
void I2C_WriteByte(uint8_t data) { I2C1->D = data; I2C_Wait(); }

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

    uint8_t dummy = I2C1->D; (void)dummy; I2C_Wait();
    *sec   = bcdToDec(I2C1->D & 0x7F); I2C_Wait();
    *min   = bcdToDec(I2C1->D & 0x7F); I2C_Wait();
    *hour  = bcdToDec(I2C1->D & 0x3F); I2C_Wait();
    dummy  = I2C1->D; (void)dummy;     I2C_Wait();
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
// CONTROL DE ALARMA 1 DEL DS3231
// ==========================================
void DS3231_ClearAlarmFlag(void) {
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x0F); // Registro Status
    I2C_WriteByte(0x00); // Limpiar A1F para que el pin INT/SQW vuelva a HIGH
    I2C_Stop();
}

void DS3231_SetAlarm(uint8_t hour, uint8_t min) {
    // 1. Escribir registros de Alarma 1 (0x07 - 0x0A)
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x07);
    I2C_WriteByte(0x00);           // Segundos = 00 (A1M1 = 0)
    I2C_WriteByte(decToBcd(min));  // Minutos (A1M2 = 0)
    I2C_WriteByte(decToBcd(hour)); // Horas (A1M3 = 0)
    I2C_WriteByte(0x80);           // A1M4 = 1 (Coincidencia diaria por H:M:S)
    I2C_Stop();
    delay_ms(2);

    // 2. Habilitar salida física de interrupción INT/SQW para Alarma 1
    I2C_Start();
    I2C_WriteByte((DS3231_ADDR << 1) | 0);
    I2C_WriteByte(0x0E); // Registro Control
    I2C_WriteByte(0x05); // INTCN = 1, A1IE = 1
    I2C_Stop();
    delay_ms(2);

    // 3. Limpiar cualquier bandera previa
    DS3231_ClearAlarmFlag();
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
    MAX7219_Write(0x0C, 0x00); // Reinicio lógico
    MAX7219_Write(0x0F, 0x00); // Apagar Display Test
    MAX7219_Write(0x09, 0x3F); // Decode Mode Code-B en dígitos 0 al 5
    MAX7219_Write(0x0B, 0x05); // Scan Limit: 6 dígitos (0-5) para activar DIG 5 (Pin 10)
    MAX7219_Write(0x0A, 0x08); // Brillo medio-alto
    MAX7219_Write(0x0C, 0x01); // Encender display

    // Apagar dígitos no usados (DIG 1 = reg 2 [dañado], DIG 4 = reg 5)
    MAX7219_Write(2, 0x0F);
    MAX7219_Write(5, 0x0F);
}

void MAX7219_DisplayTime(uint8_t hour, uint8_t min) {
    MAX7219_Write(4, (hour / 10) % 10);         // DIG 3 (Izquierda)
    MAX7219_Write(3, (hour % 10) | 0x80);       // DIG 2 (Centro-Izq + punto decimal)
    MAX7219_Write(6, (min / 10) % 10);          // DIG 5 (Pin 10 -> Centro-Der)
    MAX7219_Write(1, min % 10);                 // DIG 0 (Derecha)
}

// ==========================================
// CONFIGURACIÓN DEL KEYPAD (PUERTO B)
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
// HARDWARE DE ALARMA E INTERRUPCIÓN (PTD4, PTE2, PTE3)
// ==========================================
void GPIO_Alarm_Init(void) {
    SIM->SCGC5 |= SIM_SCGC5_PORTE_MASK | SIM_SCGC5_PORTD_MASK;

    // PTE2 (Buzzer) y PTE3 (LED) como Salidas
    PORTE->PCR[2] = PORT_PCR_MUX(1);
    PORTE->PCR[3] = PORT_PCR_MUX(1);
    PTE->PDDR |= (1 << 2) | (1 << 3);
    PTE->PCOR = (1 << 2) | (1 << 3); // Apagados por defecto

    // PTD4 como Entrada de Interrupción desde INT/SQW del RTC (Flanco de Bajada = 0x0A)
    PORTD->PCR[4] = PORT_PCR_MUX(1) | PORT_PCR_IRQC(0x0A) | PORT_PCR_PE_MASK | PORT_PCR_PS_MASK;
    PTD->PDDR &= ~(1 << 4);

    // Limpiar banderas pendientes y habilitar interrupción del Puerto D
    PORTD->ISFR = (1 << 4);
    NVIC_ClearPendingIRQ(PORTD_IRQn);
    NVIC_EnableIRQ(PORTD_IRQn);
}

void PORTD_IRQHandler(void) {
    if (PORTD->ISFR & (1 << 4)) {
        PORTD->ISFR = (1 << 4); // Limpiar bandera en KL25Z
        alarm_triggered = 1;    // Notificar al programa principal
    }
}

// ==========================================
// MÁQUINA DE ESTADOS
// ==========================================
typedef enum {
    MODE_NORMAL,
    MODE_CONFIG_TIME,
    MODE_CONFIG_DATE,
    MODE_CONFIG_ALARM,
    MODE_ALARM_RINGING
} SystemState;

SystemState current_mode = MODE_NORMAL;
char input_time[5] = "0000";
char input_date[7] = "000000";
uint8_t input_index = 0;

void Draw_Config_Screen(void) {
    char lcd_buf[17];
    LCD_Command(0x01);
    delay_ms(2);

    if (current_mode == MODE_CONFIG_TIME) {
        LCD_Command(0x80); LCD_Print("SET TIME HH:MM  ");
        LCD_Command(0xC0); sprintf(lcd_buf, "-> %c%c:%c%c [A/B] ", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(lcd_buf);
    }
    else if (current_mode == MODE_CONFIG_DATE) {
        LCD_Command(0x80); LCD_Print("SET DATE DDMMYY ");
        LCD_Command(0xC0); sprintf(lcd_buf, "-> %c%c/%c%c/%c%c [D] ", input_date[0], input_date[1], input_date[2], input_date[3], input_date[4], input_date[5]);
        LCD_Print(lcd_buf);
    }
    else if (current_mode == MODE_CONFIG_ALARM) {
        LCD_Command(0x80); LCD_Print("ALARM SET HH:MM ");
        LCD_Command(0xC0); sprintf(lcd_buf, "-> %c%c:%c%c [D/B] ", input_time[0], input_time[1], input_time[2], input_time[3]);
        LCD_Print(lcd_buf);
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

    // Asegurar que no haya alarmas viejas colgadas en el DS3231 al arrancar
    DS3231_ClearAlarmFlag();
    alarm_triggered = 0;

    LCD_Command(0x80);
    LCD_Print("System Boot...");
    delay_ms(800);
    LCD_Command(0x01);

    char buffer[17];
    uint8_t hour, min, sec, day, month, year;
    uint8_t last_sec = 255;

    while (1) {
        char key = Keypad_Scan();

        // -------------------------------------------------------------
        // DISPARADOR DE LA ALARMA (Activado por interrupción en PTD4)
        // -------------------------------------------------------------
        if (alarm_triggered && current_mode != MODE_ALARM_RINGING) {
            current_mode = MODE_ALARM_RINGING;
            LCD_Command(0x01);
            LCD_Command(0x80); LCD_Print("*** ALARM ***   ");
            LCD_Command(0xC0); LCD_Print("Press # to stop ");

            // Encender Buzzer (PTE2) y LED (PTE3)
            PTE->PSOR = (1 << 2) | (1 << 3);
        }

        switch (current_mode) {
            // ---------------------------------------------------------
            // MODO ALARMA SONANDO
            // ---------------------------------------------------------
            case MODE_ALARM_RINGING:
                if (key == '#') {
                    alarm_triggered = 0;
                    DS3231_ClearAlarmFlag();             // Liberar pin INT/SQW del RTC
                    PTE->PCOR = (1 << 2) | (1 << 3);     // Apagar Buzzer y LED
                    current_mode = MODE_NORMAL;
                    last_sec = 255;
                    LCD_Command(0x01);
                }
                break;

            // ---------------------------------------------------------
            // MODO NORMAL
            // ---------------------------------------------------------
            case MODE_NORMAL:
                DS3231_ReadTime(&hour, &min, &sec, &day, &month, &year);
                if (sec != last_sec) {
                    last_sec = sec;
                    LCD_Command(0x80); sprintf(buffer, "Date: %02d/%02d/%02d  ", day, month, year); LCD_Print(buffer);
                    LCD_Command(0xC0); sprintf(buffer, "Time: %02d:%02d:%02d  ", hour, min, sec); LCD_Print(buffer);
                    MAX7219_DisplayTime(hour, min);
                }

                if (key == 'A') { // Configurar Hora y Fecha
                    current_mode = MODE_CONFIG_TIME;
                    input_index = 0; sprintf(input_time, "0000");
                    Draw_Config_Screen();
                }
                else if (key == 'C') { // Configurar ALARMA
                    current_mode = MODE_CONFIG_ALARM;
                    input_index = 0; sprintf(input_time, "0000");
                    Draw_Config_Screen();
                }
                break;

            // ---------------------------------------------------------
            // CONFIGURAR ALARMA
            // ---------------------------------------------------------
            case MODE_CONFIG_ALARM:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key;
                    Draw_Config_Screen();
                }
                else if (key == 'D' && input_index == 4) {
                    uint8_t new_h = (input_time[0] - '0') * 10 + (input_time[1] - '0');
                    uint8_t new_m = (input_time[2] - '0') * 10 + (input_time[3] - '0');
                    if (new_h > 23) new_h = 23;
                    if (new_m > 59) new_m = 59;

                    DS3231_SetAlarm(new_h, new_m);

                    current_mode = MODE_NORMAL; last_sec = 255;
                    LCD_Command(0x01); LCD_Command(0x80); LCD_Print("ALARM SAVED!    ");
                    delay_ms(800); LCD_Command(0x01);
                }
                else if (key == 'B') {
                    current_mode = MODE_NORMAL; last_sec = 255; LCD_Command(0x01);
                }
                break;

            // ---------------------------------------------------------
            // CONFIGURAR HORA
            // ---------------------------------------------------------
            case MODE_CONFIG_TIME:
                if (key >= '0' && key <= '9' && input_index < 4) {
                    input_time[input_index++] = key; Draw_Config_Screen();
                }
                else if (key == 'A' && input_index == 4) {
                    current_mode = MODE_CONFIG_DATE; input_index = 0;
                    sprintf(input_date, "000000"); Draw_Config_Screen();
                }
                else if (key == 'B') {
                    current_mode = MODE_NORMAL; last_sec = 255; LCD_Command(0x01);
                }
                break;

            // ---------------------------------------------------------
            // CONFIGURAR FECHA
            // ---------------------------------------------------------
            case MODE_CONFIG_DATE:
                if (key >= '0' && key <= '9' && input_index < 6) {
                    input_date[input_index++] = key; Draw_Config_Screen();
                }
                else if (key == 'D' && input_index == 6) {
                    uint8_t new_h = (input_time[0] - '0') * 10 + (input_time[1] - '0');
                    uint8_t new_m = (input_time[2] - '0') * 10 + (input_time[3] - '0');
                    uint8_t new_D = (input_date[0] - '0') * 10 + (input_date[1] - '0');
                    uint8_t new_M = (input_date[2] - '0') * 10 + (input_date[3] - '0');
                    uint8_t new_Y = (input_date[4] - '0') * 10 + (input_date[5] - '0');

                    if (new_h > 23) new_h = 23;
                    if (new_m > 59) new_m = 59;
                    if (new_D < 1)  new_D = 1;
                    if (new_D > 31) new_D = 31;
                    if (new_M < 1)  new_M = 1;
                    if (new_M > 12) new_M = 12;

                    DS3231_SetTime(new_h, new_m, 0, new_D, new_M, new_Y);

                    current_mode = MODE_NORMAL; last_sec = 255;
                    LCD_Command(0x01); LCD_Command(0x80); LCD_Print("TIME SAVED!     ");
                    delay_ms(800); LCD_Command(0x01);
                }
                else if (key == 'B') {
                    current_mode = MODE_NORMAL; last_sec = 255; LCD_Command(0x01);
                }
                break;
        }
        delay_ms(10);
    }
}
