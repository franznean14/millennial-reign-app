"use client";

import type { ReactNode } from "react";
import { motion, useReducedMotion } from "motion/react";
import { cn } from "@/lib/utils";

interface SectionShellProps {
  children: ReactNode;
  className?: string;
  motionKey: string;
}

export function SectionShell({ children, className, motionKey }: SectionShellProps) {
  const reduceMotion = useReducedMotion();

  return (
    <motion.div
      key={motionKey}
      initial={reduceMotion ? false : { opacity: 0.96 }}
      animate={{ opacity: 1 }}
      transition={{ duration: reduceMotion ? 0 : 0.12 }}
      className={cn(className)}
    >
      {children}
    </motion.div>
  );
}
