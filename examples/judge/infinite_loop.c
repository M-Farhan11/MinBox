/* Never finishes: stopped when cpu.stat passes the time limit. */
int main(void) {
    volatile unsigned long i = 0;
    for (;;) i++;
}
