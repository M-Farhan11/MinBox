# Task: read n, then n integers; print their sum.
n = int(input())
print(sum(int(x) for x in input().split()[:n]))
